import Foundation
import Synchronization

public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
}

public protocol CommandRunning: Sendable {
    /// Runs `executable` to completion. `environment` nil inherits the daemon's; a `timeout` kills a command still running
    /// after it and throws `CommandTimedOut`.
    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult
}

extension CommandRunning {
    public func run(_ executable: URL, arguments: [String], currentDirectory: URL?) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: nil, timeout: nil)
    }
}

/// A command outlived its timeout and was killed.
public struct CommandTimedOut: Error, Sendable, Equatable {
    public let timeout: Duration
}

/// Runs a short-lived command to completion, draining stdout and stderr concurrently
/// so a chatty process can't deadlock on a full pipe.
///
/// Exit is observed via `terminationHandler` rather than `Process.waitUntilExit()`, which
/// can block forever on a cooperative-pool thread even after the child has exited. The
/// blocking pipe reads run on GCD threads so concurrent commands can't starve the pool.
public struct ProcessRunner: CommandRunning {
    public init() {}

    public func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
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

        let watchdog = timeout.map { timeout in
            let pid = process.processIdentifier
            // Signals the pid only, not its process group: a grandchild the command spawned may outlive the timeout.
            return Task {
                guard (try? await Task.sleep(for: timeout)) != nil else { return }
                for signal in [SIGTERM, SIGKILL] {
                    let signalled = flags.state.withLock { state -> Bool in
                        guard !state.exited else { return false }
                        state.timedOut = true
                        return kill(pid, signal) == 0
                    }
                    guard signalled, (try? await Task.sleep(for: Self.killGrace)) != nil else { return }
                }
            }
        }
        defer { watchdog?.cancel() }

        async let stdout = Self.drain(outPipe.fileHandleForReading)
        async let stderr = Self.drain(errPipe.fileHandleForReading)
        let (out, err) = try await (stdout, stderr)
        var status: Int32 = -1
        for await code in exits { status = code }
        if let timeout, flags.state.withLock({ $0.timedOut }) { throw CommandTimedOut(timeout: timeout) }
        return CommandResult(
            status: status,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
        )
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
private final class RunFlags: Sendable {
    let state = Mutex((exited: false, timedOut: false))
}
