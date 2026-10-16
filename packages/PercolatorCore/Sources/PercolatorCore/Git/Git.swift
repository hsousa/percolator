import Foundation

public struct GitError: Error, Equatable, Sendable, CustomStringConvertible {
    public let arguments: [String]
    public let status: Int32
    public let stderr: String

    public var description: String {
        "git \(arguments.joined(separator: " ")) failed (\(status)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

public struct Git: Sendable {
    public let executable: URL
    let runner: any CommandRunning

    public init(executable: URL = URL(fileURLWithPath: "/usr/bin/git"), runner: any CommandRunning = ProcessRunner()) {
        self.executable = executable
        self.runner = runner
    }

    /// Runs git in `directory`; returns stdout or throws `GitError` on a non-zero exit.
    @discardableResult
    public func run(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await runner.run(executable, arguments: arguments, currentDirectory: directory)
        guard result.status == 0 else {
            throw GitError(arguments: arguments, status: result.status, stderr: result.stderr)
        }
        return result.stdout
    }
}
