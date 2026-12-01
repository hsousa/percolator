import Foundation
import os
import PercolatorProtocol
import Synchronization

public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
}

public protocol CommandRunning: Sendable {
    /// Runs `executable` to completion. `environment` nil inherits the daemon's; a `timeout` kills a command still running
    /// after it (with its process group, so a grandchild holding the output can't outlive it) and throws `CommandTimedOut`.
    /// Cancelling the calling task kills the command the same way and throws `CancellationError`.
    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult

    /// As `run`, with `input` written to the command's stdin (then closed); nil = no stdin (`/dev/null`).
    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult

    /// As `run`, with stdout's first `outputLimit` bytes untouched (#1153: a blob's bytes, which `CommandResult`'s UTF-8
    /// string would mangle); the rest is read and dropped. Runners without it throw `CommandDataUnsupported`.
    func runData(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        outputLimit: Int
    ) async throws -> DataCommandResult
}

extension CommandRunning {
    public func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        guard input == nil else { throw CommandInputUnsupported() }
        return try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout)
    }

    public func run(_ executable: URL, arguments: [String], currentDirectory: URL?) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: nil, timeout: nil)
    }

    /// Runners that only give text can't give raw bytes.
    public func runData(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        outputLimit: Int
    ) async throws -> DataCommandResult {
        throw CommandDataUnsupported()
    }
}

/// A finished command's stdout as raw bytes (its first `outputLimit`; `truncated`: there was more, read and dropped).
public struct DataCommandResult: Sendable, Equatable {
    public let status: Int32
    public let stdout: Data
    public let truncated: Bool
    public let stderr: String
}

/// A runner that can't return raw bytes was asked to (`runData`).
public struct CommandDataUnsupported: Error, Sendable, Equatable {}

/// A command outlived its timeout and was killed.
public struct CommandTimedOut: Error, Sendable, Equatable {
    public let timeout: Duration
}

/// A runner that can't feed stdin was asked to.
public struct CommandInputUnsupported: Error, Sendable, Equatable {}

/// Runs a short-lived command to completion, draining stdout and stderr concurrently
/// so a chatty process can't deadlock on a full pipe.
///
/// Exit is observed via `terminationHandler` rather than `Process.waitUntilExit()`, which
/// can block forever on a cooperative-pool thread even after the child has exited. What blocks
/// (pipe setup under `SpawnGate`, the spawn, the stdin write) runs on a thread of its own and the
/// pipe reads hold no thread at all (read sources), never the cooperative pool or a global queue,
/// so concurrent commands can't starve either (#424).
public struct ProcessRunner: CommandRunning {
    /// Times a run's `timeout` (tests drive it); the SIGTERM-to-SIGKILL grace stays on real time.
    let clock: any Clock<Duration>

    public init() {
        clock = ContinuousClock()
    }

    init(clock: any Clock<Duration>) {
        self.clock = clock
    }

    public func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
            input: nil
        )
    }

    public func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        input: Data?
    ) async throws -> CommandResult {
        let captured: Captured
        do {
            captured = try await capture(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
                input: input
            )
        } catch let failure as LaunchFailed {
            throw failure.underlying
        }
        return CommandResult(
            status: captured.status,
            stdout: String(decoding: captured.stdout, as: UTF8.self),
            stderr: String(decoding: captured.stderr, as: UTF8.self)
        )
    }

    public func runData(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        outputLimit: Int
    ) async throws -> DataCommandResult {
        let captured: Captured
        do {
            captured = try await capture(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
                input: nil, outputLimit: outputLimit
            )
        } catch let failure as LaunchFailed {
            throw failure.underlying
        }
        return DataCommandResult(
            status: captured.status, stdout: captured.stdout, truncated: captured.stdoutTruncated,
            stderr: String(decoding: captured.stderr, as: UTF8.self)
        )
    }

    /// A finished command's raw output. `stdoutTruncated`/`stderrTruncated`: the stream passed its limit; what was kept is
    /// its first `limit` bytes (the rest was read and dropped, so the command never blocked on a full pipe).
    struct Captured: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: Data
        var stdoutTruncated: Bool
        var stderrTruncated: Bool
    }

    /// `capture` couldn't start the command (missing or not executable, pipe setup failed).
    struct LaunchFailed: Error {
        let underlying: any Error
    }

    /// As `run`, with raw output, optional per-stream byte limits (nil = unbounded), and a start failure thrown as
    /// `LaunchFailed`. A caller already cancelled throws `CancellationError` without starting the command.
    func capture(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        input: Data?, outputLimit: Int? = nil, errorLimit: Int? = nil
    ) async throws -> Captured {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let environment { process.environment = environment }

        // Buffered so the status isn't lost if the process exits before we await it.
        let (exits, exit) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // Set as soon as the exit is seen, so the timeout stops signalling the pid (which may then be reused).
        let flags = RunFlags()
        process.terminationHandler = { finished in
            flags.state.withLock { $0.exited = true }
            // `terminationStatus` is the signal number for a signal death: SIGHUP would read as exit 1 (#504).
            let signaled = finished.terminationReason == .uncaughtSignal
            exit.yield(signaled ? 128 + finished.terminationStatus : finished.terminationStatus)
            exit.finish()
        }
        let pipes: (input: Pipe?, output: Pipe, error: Pipe)
        do {
            pipes = try await Self.spawn(process, withInput: input != nil)
        } catch {
            exit.finish()
            throw LaunchFailed(underlying: error)
        }
        let (inPipe, outPipe, errPipe) = pipes

        let pid = process.processIdentifier
        if let input, let inPipe {
            // Our copy of the read end goes, so the child's exit closes the pipe; a write after that fails with EPIPE
            // instead of raising SIGPIPE (tests run without the daemon's SIGPIPE ignore).
            try? inPipe.fileHandleForReading.close()
            let writer = inPipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            // A thread of its own, never a global queue: once other blocking work there used up its threads, the write
            // never ran, so the command never saw EOF and never exited (#424).
            Thread.detachNewThread {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        // Foundation's `Process` spawns the child as the leader of its own process group; the timeout signals the whole
        // group so a grandchild holding a pipe (`sleep … &`) can't keep `drain` blocked. A leader that already exited
        // (ESRCH) still had its own group, which may live on in that grandchild. Fall back to the pid alone only if the
        // child demonstrably shares another group.
        // Not covered: a pipe holder that left the group (`setsid`, its own job control) is out of reach, and `drain`
        // waits for it to close the pipe. No drain deadline: commands run here don't do that.
        let pgid = getpgid(pid)
        let ownGroup = pgid == pid || (pgid == -1 && errno == ESRCH)
        /// SIGTERM, then SIGKILL after `killGrace`, until the command and its pipes are gone. `timedOut` marks the run as
        /// killed by its deadline rather than by cancellation. Returns once signalling is over (or its task is cancelled).
        @Sendable func terminate(timedOut: Bool) async {
            for signal in [SIGTERM, SIGKILL] {
                let signalled = flags.state.withLock { state in
                    Self.signal(&state, signal: signal, ownGroup: ownGroup, timedOut: timedOut) { sig in
                        ownGroup ? killpg(pid, sig) : kill(pid, sig)
                    }
                }
                guard signalled, (try? await Task.sleep(for: Self.killGrace)) != nil else { return }
            }
        }
        let clock = clock
        let watchdog = timeout.map { timeout in
            Task {
                guard (try? await clock.sleep(for: timeout)) != nil else { return }
                await terminate(timedOut: true)
            }
        }
        defer { watchdog?.cancel() }

        // Cancelling the caller kills the command rather than waiting it out; the kill runs in a task of its own because
        // the cancelled one can no longer sleep through the grace period. It ends by itself once the command is gone.
        // The exit wait is inside the handler (a cancel after the pipes closed still kills) and runs in an uncancelled
        // task: iterating `exits` in the cancelled caller ends at once, returning before the child is reaped (#610).
        // Bounded: a cancel or the deadline SIGKILLs the group after `killGrace`.
        let (out, err, status) = try await withTaskCancellationHandler {
            async let stdout = Self.drain(outPipe.fileHandleForReading, limit: outputLimit)
            async let stderr = Self.drain(errPipe.fileHandleForReading, limit: errorLimit)
            let (out, err) = try await (stdout, stderr)
            flags.state.withLock { $0.drained = true }
            let status = await Task {
                var status: Int32 = -1
                for await code in exits { status = code }
                return status
            }.value
            return (out, err, status)
        } onCancel: {
            Task { await terminate(timedOut: false) }
        }
        if let timeout, flags.state.withLock({ $0.timedOut }) { throw CommandTimedOut(timeout: timeout) }
        if flags.state.withLock({ $0.cancelled }) { throw CancellationError() }
        return Captured(
            status: status, stdout: out.data, stderr: err.data, stdoutTruncated: out.truncated, stderrTruncated: err.truncated
        )
    }

    /// One signalling step. The group outlives its leader while a member holds a pipe, so it is signalled until both
    /// pipes close; the pid alone is never signalled after its exit (it may be reused). A timeout/cancel is recorded only
    /// when `send` (returns the `killpg`/`kill` result) reached a process: a group that is already gone means the command
    /// finished on its own and only its drain or exit handler was late, so its result stands. Returns whether it was delivered.
    static func signal(
        _ state: inout RunFlags.State, signal: Int32, ownGroup: Bool, timedOut: Bool, send: (Int32) -> Int32
    ) -> Bool {
        if ownGroup {
            guard !(state.exited && state.drained) else { return false }
        } else {
            guard !state.exited else { return false }
        }
        guard send(signal) == 0 else { return false }
        if timedOut { state.timedOut = true } else { state.cancelled = true }
        return true
    }

    /// Makes the pipes (under `SpawnGate`) and starts `process`, on a thread of its own (#424): both block, waiting for the
    /// gate and in `posix_spawn`, which take seconds on a loaded machine (measured in full test runs: 12-15 of 19 cooperative
    /// threads parked on the gate, 10 in `posix_spawn` at once), and the cooperative pool must keep running every other task
    /// meanwhile. The spawn itself is outside the gate: `Process` gives the child stdio only, so it needs no exclusion from
    /// descriptor setup (`SpawnGatePipeTests`).
    private static func spawn(_ process: Process, withInput: Bool) async throws -> (input: Pipe?, output: Pipe, error: Pipe) {
        let gate = SpawnGate.current
        return try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(with: Result {
                    let inPipe = withInput ? gate.makePipe() : nil
                    let outPipe = gate.makePipe()
                    let errPipe = gate.makePipe()
                    process.standardInput = inPipe ?? FileHandle.nullDevice
                    process.standardOutput = outPipe
                    process.standardError = errPipe
                    try process.run()
                    Self.signpostSpawn(process)
                    return (inPipe, outPipe, errPipe)
                })
            }
        }
    }

    /// A started git process, for the perf trace (#626): counted at the spawn, past `GitGate` and cancellations.
    private static func signpostSpawn(_ process: Process) {
        guard Perf.daemon.isEnabled, process.executableURL?.lastPathComponent == "git" else { return }
        let subcommand = Git.subcommand(process.arguments ?? [])
        Perf.daemon.emitEvent(Perf.Name.gitSpawn, "\(subcommand, privacy: .public)")
    }

    /// How long a timed-out command has between SIGTERM and SIGKILL.
    static let killGrace: Duration = .seconds(1)

    /// Reads to EOF without holding a thread: a read source on a private queue takes each chunk as it arrives (#424). A
    /// blocking read per pipe on a global queue held a thread for the command's whole life, and enough concurrent commands
    /// (two reads each) used up every thread those queues may have (`kern.wq_max_constrained_threads`, 90 on an 18-core Mac):
    /// all other work queued there stalled, this runner's stdin writes included, so `cat`/`check-ignore --stdin` never saw
    /// EOF and never exited. A thread per read instead (thousands at once in a full test run) made GCD timers late: tests
    /// bounded by them failed in most full runs.
    private static func drain(_ handle: FileHandle, limit: Int?) async throws -> (data: Data, truncated: Bool) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        return try await withCheckedThrowingContinuation { continuation in
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: drainQueue)
            let state = DrainState(limit: limit)
            source.setEventHandler {
                if state.readAvailable(from: fd) { source.cancel() }
            }
            // After the last event handler; the handle (and so the descriptor) lives until then.
            source.setCancelHandler { [handle] in
                _ = handle
                continuation.resume(with: state.outcome)
            }
            source.activate()
        }
    }

    /// One drain's bytes. Only its source's handlers touch it, and a source never runs them concurrently.
    private final class DrainState: @unchecked Sendable {
        private var collected = Data()
        private var truncated = false
        private var failure: (any Error)?
        private let limit: Int?
        private var chunk: [UInt8]

        /// Bytes past `limit` are read and dropped; the buffer never exceeds what can be kept (≥ 4 KiB per read).
        init(limit: Int?) {
            self.limit = limit
            chunk = [UInt8](repeating: 0, count: min(64 * 1024, max(limit ?? .max, 4096)))
        }

        var outcome: Result<(data: Data, truncated: Bool), any Error> {
            failure.map { .failure($0) } ?? .success((collected, truncated))
        }

        /// Reads what is ready; true at EOF or on a read error.
        func readAvailable(from fd: Int32) -> Bool {
            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    let room = limit.map { max(0, $0 - collected.count) } ?? count
                    collected.append(contentsOf: chunk[0 ..< min(count, room)])
                    if count > room { truncated = true }
                    continue
                }
                if count == 0 { return true }
                if errno == EAGAIN || errno == EINTR { return false }
                failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                return true
            }
        }
    }

    /// Runs the read sources' handlers: each only copies what is ready, never waits.
    private static let drainQueue = DispatchQueue(label: "percolator.process-runner.drain", attributes: .concurrent)
}

/// What `ProcessRunner.run` shares with its termination handler and timeout.
final class RunFlags: Sendable {
    typealias State = (exited: Bool, drained: Bool, timedOut: Bool, cancelled: Bool)
    let state = Mutex<State>((exited: false, drained: false, timedOut: false, cancelled: false))
}
