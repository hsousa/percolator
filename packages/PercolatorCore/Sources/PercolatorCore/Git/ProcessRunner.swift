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

        try process.run()
        nonisolated(unsafe) let outHandle = outPipe.fileHandleForReading
        nonisolated(unsafe) let errHandle = errPipe.fileHandleForReading
        async let stdout = Self.drain(outHandle)
        async let stderr = Self.drain(errHandle)
        let (out, err) = try await (stdout, stderr)
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
        )
    }

    private static func drain(_ handle: FileHandle) async throws -> Data {
        nonisolated(unsafe) let handle = handle
        return try await Task.detached { try handle.readToEnd() ?? Data() }.value
    }
}
