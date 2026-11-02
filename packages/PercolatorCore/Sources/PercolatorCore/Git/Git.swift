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
    /// How long a git command may run before it is killed (with its process group) and `CommandTimedOut` is thrown.
    public static let defaultTimeout: Duration = .seconds(120)

    public let executable: URL
    let runner: any CommandRunning
    let timeout: Duration

    public init(
        executable: URL = URL(fileURLWithPath: "/usr/bin/git"), runner: any CommandRunning = ProcessRunner(),
        timeout: Duration = Git.defaultTimeout
    ) {
        self.executable = executable
        self.runner = runner
        self.timeout = timeout
    }

    /// The daemon's environment with git kept non-interactive (`GIT_TERMINAL_PROMPT=0`: a credential or host-key question
    /// fails instead of waiting on a terminal nobody has) and `GIT_OPTIONAL_LOCKS=0` (`status` and friends don't take
    /// `index.lock` to refresh the index, so they can't make an agent's `git commit` fail).
    static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        // English messages: callers match stderr text (`WorktreeService.isAlreadyCheckedOut`).
        environment["LC_ALL"] = "C"
        return environment
    }

    /// Runs git in `directory`; returns stdout or throws `GitError` on a non-zero exit, `CommandTimedOut` past `timeout`
    /// (this call's, else the instance's). `input` goes to git's stdin. Cancelling the calling task kills the command.
    @discardableResult
    public func run(_ arguments: [String], in directory: URL, input: Data? = nil, timeout: Duration? = nil) async throws -> String {
        let result = try await runner.run(
            executable, arguments: arguments, currentDirectory: directory, environment: Self.environment(),
            timeout: timeout ?? self.timeout, input: input
        )
        guard result.status == 0 else {
            throw GitError(arguments: arguments, status: result.status, stderr: result.stderr)
        }
        return result.stdout
    }
}
