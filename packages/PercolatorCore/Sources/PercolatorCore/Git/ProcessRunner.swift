import Foundation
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
}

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
/// can block forever on a cooperative-pool thread even after the child has exited. The
/// blocking pipe reads run on GCD threads so concurrent commands can't starve the pool.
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
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let environment { process.environment = environment }
        let inPipe = input.map { _ in SpawnGate.makePipe() }
        process.standardInput = inPipe ?? FileHandle.nullDevice
        let outPipe = SpawnGate.makePipe()
        let errPipe = SpawnGate.makePipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Buffered so the status isn't lost if the process exits before we await it.
        let (exits, exit) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // Set as soon as the exit is seen, so the timeout stops signalling the pid (which may then be reused).
        let flags = RunFlags()
        process.terminationHandler = { finished in
            flags.state.withLock { $0.exited = true }
            exit.yield(finished.terminationStatus)
            exit.finish()
        }
        do {
            try SpawnGate.withLock { try process.run() }
        } catch {
            exit.finish()
            throw error
        }

        let pid = process.processIdentifier
        if let input, let inPipe {
            // Our copy of the read end goes, so the child's exit closes the pipe; a write after that fails with EPIPE
            // instead of raising SIGPIPE (tests run without the daemon's SIGPIPE ignore).
            try? inPipe.fileHandleForReading.close()
            let writer = inPipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async {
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
        let (out, err) = try await withTaskCancellationHandler {
            async let stdout = Self.drain(outPipe.fileHandleForReading)
            async let stderr = Self.drain(errPipe.fileHandleForReading)
            return try await (stdout, stderr)
        } onCancel: {
            Task { await terminate(timedOut: false) }
        }
        flags.state.withLock { $0.drained = true }
        var status: Int32 = -1
        for await code in exits { status = code }
        if let timeout, flags.state.withLock({ $0.timedOut }) { throw CommandTimedOut(timeout: timeout) }
        if flags.state.withLock({ $0.cancelled }) { throw CancellationError() }
        return CommandResult(
            status: status,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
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

    /// How long a timed-out command has between SIGTERM and SIGKILL.
    static let killGrace: Duration = .seconds(1)

    private static func drain(_ handle: FileHandle) async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try handle.readToEnd() ?? Data() })
            }
        }
    }
}

/// What `ProcessRunner.run` shares with its termination handler and timeout.
final class RunFlags: Sendable {
    typealias State = (exited: Bool, drained: Bool, timedOut: Bool, cancelled: Bool)
    let state = Mutex<State>((exited: false, drained: false, timedOut: false, cancelled: false))
}
