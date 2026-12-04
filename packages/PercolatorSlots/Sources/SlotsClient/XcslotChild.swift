import Foundation
import Synchronization

/// One `xcslot` process whose stdout is read as lines (`watch --json`): `lines` ends once stdout is drained (push: and
/// stderr too, and the child has exited, so `stderrTail` is whole then; pull: at EOF, when `exit` may still be nil for a moment); then `exit` tells how. stdin is `/dev/null`; stderr is kept (last `stderrLimit` bytes) for logs.
/// Push (default): stdout is read as it comes, only the newest 64 unread lines kept (a status stream). Pull (`follow`):
/// stdout is read only while the consumer asks for a line, so nothing is dropped and a slow consumer holds the child
/// back on its writes (backpressure).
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
        /// Push: stderr read to its end (#1234: a tail read when `lines` ended could still be empty).
        var stderrDrained = false
        var exited: Exit?
        var finished = false
    }

    /// Starts `binary arguments…` with exactly `environment`. Throws when it can't be launched.
    /// - Parameter pull: read stdout only on demand (see the type); `maxLineBytes` caps a line either way.
    public convenience init(
        binary: URL, arguments: [String], environment: [String: String], pull: Bool = false, maxLineBytes: Int = maxLineBytes
    ) throws {
        if pull {
            try self.init(pulling: binary, arguments: arguments, environment: environment, maxLineBytes: maxLineBytes)
        } else {
            try self.init(pushing: binary, arguments: arguments, environment: environment, maxLineBytes: maxLineBytes)
        }
    }

    private init(pushing binary: URL, arguments: [String], environment: [String: String], maxLineBytes: Int) throws {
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
            for line in state.withLock({ Self.split(&$0, data, limit: maxLineBytes) }) { continuation.yield(line) }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Self.finish(state, continuation, stderrDrained: true)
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

    private init(pulling binary: URL, arguments: [String], environment: [String: String], maxLineBytes: Int) throws {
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
        let reader = PullReader(handle: out.fileHandleForReading, limit: maxLineBytes)
        lines = AsyncStream(unfolding: { await reader.next() }, onCancel: { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        })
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
        process.terminationHandler = { process in
            let exit: Exit = process.terminationReason == .uncaughtSignal ? .signal(process.terminationStatus) : .status(process.terminationStatus)
            state.withLock { $0.exited = exit }
        }
        do {
            try process.run()
        } catch {
            err.fileHandleForReading.readabilityHandler = nil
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
        _ state: Shared, _ continuation: AsyncStream<String>.Continuation, drained: Bool = false,
        stderrDrained: Bool = false, exit: Exit? = nil
    ) {
        let (done, tail) = state.withLock { state -> (Bool, String?) in
            if drained { state.drained = true }
            if stderrDrained { state.stderrDrained = true }
            if let exit { state.exited = exit }
            guard state.drained, state.stderrDrained, state.exited != nil, !state.finished else { return (false, nil) }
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

/// Pull-mode stdout: stdout's `readabilityHandler` is armed only while a `next()` waits and disarmed once it has a line,
/// so an unread child blocks on its writes and a waiting one pins no thread (the handler runs only when data is there).
/// Lines are split like `XcslotChild.split` (empty dropped, one past `limit` dropped whole; a last line without its
/// newline still counts). One consumer at a time.
private final class PullReader: Sendable {
    private struct State {
        var split = XcslotChild.State()
        var ready: [String] = []
        var done = false
        var waiter: CheckedContinuation<String?, Never>?
    }

    private let handle: FileHandle
    private let limit: Int
    private let state = Mutex(State())

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
    }

    func next() async -> String? {
        await withCheckedContinuation { continuation in
            let answer = state.withLock { state -> String?? in
                if !state.ready.isEmpty { return .some(state.ready.removeFirst()) }
                if state.done { return .some(nil) }
                state.waiter = continuation
                return nil
            }
            if let answer {
                continuation.resume(returning: answer)
                return
            }
            handle.readabilityHandler = { [self] handle in received(handle.availableData) }
        }
    }

    private func received(_ data: Data) {
        let (waiter, answer) = state.withLock { state -> (CheckedContinuation<String?, Never>?, String?) in
            if data.isEmpty {
                state.done = true
                if !state.split.skipping, !state.split.buffer.isEmpty {
                    state.ready.append(String(decoding: state.split.buffer, as: UTF8.self))
                }
                state.split.buffer = []
            } else {
                state.ready += XcslotChild.split(&state.split, data, limit: limit)
            }
            guard state.waiter != nil, !state.ready.isEmpty || state.done else { return (nil, nil) }
            defer { state.waiter = nil }
            return (state.waiter, state.ready.isEmpty ? nil : state.ready.removeFirst())
        }
        guard let waiter else { return }
        // Disarmed before resuming: the next `next()` arms it again.
        handle.readabilityHandler = nil
        waiter.resume(returning: answer)
    }
}
