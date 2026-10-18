import Foundation

/// What a hand-off terminal runs: the agent's binary with explicit arguments, spawned directly as the terminal's process.
/// No shell ever parses them, so nothing in a model name, a system prompt or a path can be read as shell syntax (fish,
/// csh and others don't share POSIX quoting).
struct TerminalProgram: Sendable, Equatable {
    let executable: URL
    let arguments: [String]

    /// What `TerminalInfo.command` shows: every word POSIX-quoted. Display only; it is never run.
    var displayCommand: String {
        ([executable.path] + arguments).map(ClaudeLaunch.quote).joined(separator: " ")
    }
}

/// How to start a session's terminal: the shell's arguments and its environment.
enum TerminalLaunch {
    static let maxTerminalsPerSession = 16

    /// `-l -i`, plus `-c <command>` for a preset with a command.
    static func arguments(command: String?) -> [String] {
        var arguments = ["-l", "-i"]
        if let command { arguments += ["-c", command] }
        return arguments
    }

    /// The user's login-shell environment with config `env` on top, then (for an agent's terminal) `agent.env` without the
    /// nesting markers, then the terminal identity, which always wins. Nothing from the daemon's own process environment
    /// is included.
    static func environment(base: [String: String], config: ResolvedConfig, isAgent: Bool = false) -> [String: String] {
        var environment = base
        environment.merge(config.env) { _, new in new }
        if isAgent {
            for name in ClaudeLaunch.strippedVariables { environment[name] = nil }
            environment.merge(config.agentEnv) { _, new in new }
        }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Percolator"
        return environment
    }
}
