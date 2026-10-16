import Foundation

public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
}

public protocol CommandRunning: Sendable {
    func run(_ executable: URL, arguments: [String], currentDirectory: URL?) async throws -> CommandResult
}

/// Runs a short-lived command to completion, draining stdout and stderr concurrently
/// so a chatty process can't deadlock on a full pipe.
///
/// Exit is observed via `terminationHandler` rather than `Process.waitUntilExit()`, which
/// can block forever on a cooperative-pool thread even after the child has exited. The
/// blocking pipe reads run on GCD threads so concurrent commands can't starve the pool.
public struct ProcessRunner: CommandRunning {
    public init() {}

    public func run(_ executable: URL, arguments: [String], currentDirectory: URL?) async throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Buffered so the status isn't lost if the process exits before we await it.
        let (exits, exit) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        process.terminationHandler = { finished in
            exit.yield(finished.terminationStatus)
            exit.finish()
        }
        do {
            try process.run()
        } catch {
            exit.finish()
            throw error
        }

        async let stdout = Self.drain(outPipe.fileHandleForReading)
        async let stderr = Self.drain(errPipe.fileHandleForReading)
        let (out, err) = try await (stdout, stderr)
        var status: Int32 = -1
        for await code in exits { status = code }
        return CommandResult(
            status: status,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
        )
    }

    private static func drain(_ handle: FileHandle) async throws -> Data {
        nonisolated(unsafe) let handle = handle
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try handle.readToEnd() ?? Data() })
            }
        }
    }
}
