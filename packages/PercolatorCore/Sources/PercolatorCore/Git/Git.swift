import Foundation

public struct GitError: Error, Equatable, Sendable, CustomStringConvertible {
    public let arguments: [String]
    public let status: Int32
    public let stderr: String
    /// Kept for the description only: some failures (`commit` with nothing to commit) explain themselves on stdout.
    public let stdout: String

    public init(arguments: [String], status: Int32, stderr: String, stdout: String = "") {
        self.arguments = arguments
        self.status = status
        self.stderr = stderr
        self.stdout = stdout
    }

    public var description: String {
        let stderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = stderr.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : stderr
        return "git \(arguments.joined(separator: " ")) failed (\(status)): \(reason)"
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

    /// Added for a network command nobody asked for: no askpass program or credential-manager window. An SSH agent
    /// that confirms each use still asks.
    static let unattended = ["GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never", "GCM_INTERACTIVE": "never"]

    /// Runs git in `directory`; returns stdout or throws `GitError` on a non-zero exit, `CommandTimedOut` past `timeout`
    /// (this call's, else the instance's). `input` goes to git's stdin, `environment` is added to git's. Cancelling the
    /// calling task kills the command.
    @discardableResult
    public func run(
        _ arguments: [String], in directory: URL, input: Data? = nil, timeout: Duration? = nil, environment: [String: String] = [:]
    ) async throws -> String {
        let result = try await runner.run(
            executable, arguments: arguments, currentDirectory: directory,
            environment: Self.environment().merging(environment) { _, added in added },
            timeout: timeout ?? self.timeout, input: input
        )
        guard result.status == 0 else {
            throw GitError(arguments: arguments, status: result.status, stderr: result.stderr, stdout: result.stdout)
        }
        return result.stdout
    }

    /// As `run`, returning stdout's first `limit` bytes untouched; `truncated`: git wrote more (read and dropped).
    public func data(_ arguments: [String], in directory: URL, limit: Int) async throws -> (data: Data, truncated: Bool) {
        let result = try await runner.runData(
            executable, arguments: arguments, currentDirectory: directory, environment: Self.environment(), timeout: timeout,
            outputLimit: limit
        )
        guard result.status == 0 else {
            throw GitError(arguments: arguments, status: result.status, stderr: result.stderr, stdout: "")
        }
        return (result.stdout, result.truncated)
    }

    /// Global options whose value is the next argument (`--git-dir=x` forms are one argument).
    private static let optionsWithValue: Set<String> = ["-c", "-C", "--git-dir", "--work-tree", "--namespace", "--config-env", "--super-prefix"]

    /// The git subcommand in `arguments`, past global options and their values: what a perf trace counts spawns by
    /// (#626, `ProcessRunner`).
    static func subcommand(_ arguments: [String]) -> String {
        var index = arguments.startIndex
        while index < arguments.endIndex, arguments[index].hasPrefix("-") {
            index += optionsWithValue.contains(arguments[index]) ? 2 : 1
        }
        return index < arguments.endIndex ? arguments[index] : "git"
    }
}
