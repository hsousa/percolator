import Foundation
import Synchronization

/// One `xcslot` process whose stdout is read as lines (`watch --json`): `lines` ends once the child has exited and its
/// stdout is drained; then `exit` tells how. stdin is `/dev/null`; stderr is kept (last `stderrLimit` bytes) for logs.
public final class XcslotChild: Sendable {
    /// A line longer than this is dropped whole (a broken writer must not grow the buffer without bound).
    public static let maxLineBytes = 32 << 20
    static let stderrLimit = 4096

    /// How the child ended.
    public enum Exit: Sendable, Equatable {
        case status(Int32)
        case signal(Int32)
    }

    public let lines: AsyncStream<String>

    private let process: Process
    private let state = Shared()

    private final class Shared: Sendable {
        let mutex = Mutex(State())
        func withLock<R>(_ body: (inout State) -> R) -> R { mutex.withLock { body(&$0) } }
    }

    struct State {
        var buffer: [UInt8] = []
        var skipping = false
        var stderr: [UInt8] = []
        var drained = false
        var exited: Exit?
        var finished = false
    }

    /// Starts `binary arguments…` with exactly `environment`. Throws when it can't be launched.
    public init(binary: URL, arguments: [String], environment: [String: String]) throws {
        let (lines, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(64))
        self.lines = lines
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        self.process = process
        let state = state
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Self.finish(state, continuation, drained: true)
                return
            }
            for line in state.withLock({ Self.split(&$0, data) }) { continuation.yield(line) }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            state.withLock { state in
                state.stderr.append(contentsOf: data)
                if state.stderr.count > Self.stderrLimit { state.stderr.removeFirst(state.stderr.count - Self.stderrLimit) }
            }
        }
        // Set before `run()`: a child that exits at once still reports.
        process.terminationHandler = { process in
            let exit: Exit = process.terminationReason == .uncaughtSignal ? .signal(process.terminationStatus) : .status(process.terminationStatus)
            Self.finish(state, continuation, exit: exit)
        }
        do {
            try process.run()
        } catch {
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw error
        }
    }

    /// How it ended; nil while it runs.
    public var exit: Exit? { state.withLock { $0.exited } }

    /// The end of what it wrote to stderr, trimmed.
    public var stderrTail: String {
        String(decoding: state.withLock { $0.stderr }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// SIGTERM, if it still runs.
    public func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private static func finish(
        _ state: Shared, _ continuation: AsyncStream<String>.Continuation, drained: Bool = false, exit: Exit? = nil
    ) {
        let (done, tail) = state.withLock { state -> (Bool, String?) in
            if drained { state.drained = true }
            if let exit { state.exited = exit }
            guard state.drained, state.exited != nil, !state.finished else { return (false, nil) }
            state.finished = true
            // A last line without its newline still counts.
            let tail = state.skipping || state.buffer.isEmpty ? nil : String(decoding: state.buffer, as: UTF8.self)
            state.buffer = []
            return (true, tail)
        }
        guard done else { return }
        if let tail { continuation.yield(tail) }
        continuation.finish()
    }

    /// Appends `data`, returns the complete lines (empty ones dropped; one past `limit` bytes dropped whole).
    static func split(_ state: inout State, _ data: Data, limit: Int = maxLineBytes) -> [String] {
        var lines: [String] = []
        for byte in data {
            if byte == 0x0A {
                if !state.skipping, !state.buffer.isEmpty { lines.append(String(decoding: state.buffer, as: UTF8.self)) }
                state.buffer.removeAll(keepingCapacity: true)
                state.skipping = false
            } else if !state.skipping {
                state.buffer.append(byte)
                if state.buffer.count > limit {
                    state.buffer = []
                    state.skipping = true
                }
            }
        }
        return lines
    }
}
