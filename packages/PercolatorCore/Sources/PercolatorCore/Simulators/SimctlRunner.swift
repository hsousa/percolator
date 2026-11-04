import Foundation
import PercolatorProtocol

protocol SimctlRunning: Sendable {
    func run(_ arguments: [String]) async throws -> Data
}

enum SimctlError: Error, Equatable {
    case failed(status: Int32, message: String)
    case timedOut
    case xcrunMissing
    case outputTooLarge
}

/// Owns one `Process` and the kill decision. `kill()` is idempotent and safe from any thread (deadline timer,
/// task cancellation); `expired` records that the deadline (not the child) ended the run.
private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var expiredFlag = false
    private var cancelledFlag = false

    init(_ process: Process) { self.process = process }

    var expired: Bool { lock.withLock { expiredFlag } }
    var cancelled: Bool { lock.withLock { cancelledFlag } }

    func expire() {
        let running = lock.withLock { () -> Bool in
            guard process.isRunning else { return false }
            expiredFlag = true
            return true
        }
        if running { kill() }
    }

    func cancel() {
        lock.withLock { cancelledFlag = true }
        kill()
    }

    /// SIGTERM, then SIGKILL after a grace period if the child ignores it.
    func kill() {
        let pid = lock.withLock { () -> pid_t? in
            guard process.isRunning else { return nil }
            process.terminate()
            return process.processIdentifier
        }
        guard pid != nil else { return }
        DispatchQueue(label: "percolator.simctl.kill").asyncAfter(deadline: .now() + 2) { [self] in
            lock.withLock { if process.isRunning { Foundation.kill(process.processIdentifier, SIGKILL) } }
        }
    }
}

/// Accumulates at most `limit` bytes while still draining the pipe, so a chatty child never blocks on a full pipe.
private final class CappedReader: @unchecked Sendable {
    private(set) var data = Data()
    private(set) var truncated = false
    init(handle: FileHandle, limit: Int, group: DispatchGroup) {
        group.enter()
        DispatchQueue.global().async { [self] in
            defer { group.leave() }
            while let chunk = try? handle.read(upToCount: 64 << 10), !chunk.isEmpty {
                let room = limit - data.count
                if chunk.count <= room { data.append(chunk) } else {
                    if room > 0 { data.append(chunk.prefix(room)) }
                    truncated = true
                }
            }
        }
    }
}

/// Runs `xcrun simctl <arguments>` with a deadline and an output cap (exceeding it throws `outputTooLarge`, never a truncated result). Public tooling only; private-API work is the
/// worker's (`Simulators/AGENTS.md`). Blocking pipe reads and the wait live on GCD threads, never the cooperative pool.
struct ProcessSimctlRunner: SimctlRunning {
    var deadline: Duration = .seconds(30)
    var outputLimit: Int = 16 << 20
    var executable = URL(filePath: "/usr/bin/xcrun")
    var prefixArguments = ["simctl"]

    init(deadline: Duration = .seconds(30), outputLimit: Int = 16 << 20,
         executable: URL = URL(filePath: "/usr/bin/xcrun"), prefixArguments: [String] = ["simctl"]) {
        self.deadline = deadline
        self.outputLimit = outputLimit
        self.executable = executable
        self.prefixArguments = prefixArguments
    }

    func run(_ arguments: [String]) async throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = prefixArguments + arguments
        let state = RunState(process)
        let seconds = Double(deadline.components.seconds) + Double(deadline.components.attoseconds) / 1e18
        let limit = outputLimit
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result { try Self.runBlocking(process, state: state, deadline: seconds, limit: limit) })
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static let killQueue = DispatchQueue(label: "percolator.simctl.deadline", qos: .userInitiated)

    private static func runBlocking(_ process: Process, state: RunState, deadline: Double, limit: Int) throws -> Data {
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw SimctlError.xcrunMissing }
        // The parent's copies of the write ends must close or the readers never see EOF.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        let group = DispatchGroup()
        let stdout = CappedReader(handle: out.fileHandleForReading, limit: limit, group: group)
        let stderr = CappedReader(handle: err.fileHandleForReading, limit: 4096, group: group)
        // Own queue: under load the global pool can be saturated by blocked readers, which would delay the kill.
        let started = ContinuousClock.now
        let timer = DispatchWorkItem { state.expire() }
        killQueue.asyncAfter(deadline: .now() + deadline, execute: timer)
        if state.cancelled { state.kill() }
        process.waitUntilExit()
        group.wait()
        timer.cancel()
        if state.cancelled { throw CancellationError() }
        // A late timer must not turn a run that overran its deadline into a success.
        if state.expired || ContinuousClock.now - started > .seconds(deadline) { throw SimctlError.timedOut }
        if stdout.truncated { throw SimctlError.outputTooLarge }
        guard process.terminationStatus == 0 else {
            throw SimctlError.failed(status: process.terminationStatus, message: String(decoding: stderr.data, as: UTF8.self))
        }
        return stdout.data
    }
}
