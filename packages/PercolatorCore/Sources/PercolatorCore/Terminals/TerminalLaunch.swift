import Foundation

/// What a hand-off terminal runs: the binary with explicit arguments, spawned directly as the terminal's process. No
/// shell ever parses them, so nothing in a model name, a system prompt or a path can be read as shell syntax (fish, csh
/// and others don't share POSIX quoting).
struct TerminalProgram: Sendable, Equatable {
    let executable: URL
    let arguments: [String]
    /// The session's account variables (the provider's `accountOverlay`), set on the terminal's environment; `[:]` for the
    /// default account.
    var accountOverlay: [String: String] = [:]
    /// Variables the provider's launch needs that must stay off argv (Codex's percolator MCP token, #539), set last on the
    /// terminal's environment (after `agent.env`); `[:]` when none.
    var launchVariables: [String: String] = [:]
    /// The provider's nesting markers (`AgentProvider.strippedVariables`), removed from the terminal's environment.
    var strippedVariables: Set<String>

    /// What `TerminalInfo.command` shows: every word POSIX-quoted. Display only; it is never run.
    var displayCommand: String {
        ([executable.path] + arguments).map(ShellQuoting.quote).joined(separator: " ")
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

    /// The user's login-shell environment with (for an agent's terminal) the account overlay, then config `env` on top, then
    /// (for an agent's terminal) without `strippedVariables` (its provider's nesting markers, carried by its
    /// `TerminalProgram`) and with `agent.env`, then its `launchVariables`, then the terminal identity, which always wins. A
    /// plain terminal ignores `accountOverlay`, `strippedVariables` and `launchVariables`. Nothing from the daemon's own
    /// process environment is included.
    static func environment(
        base: [String: String], config: ResolvedConfig, isAgent: Bool = false, accountOverlay: [String: String] = [:],
        strippedVariables: Set<String> = [], launchVariables: [String: String] = [:]
    ) -> [String: String] {
        var environment = base
        if isAgent { environment.merge(accountOverlay) { _, new in new } }
        environment.merge(config.env) { _, new in new }
        if isAgent {
            for name in strippedVariables { environment[name] = nil }
            environment.merge(config.agentEnv) { _, new in new }
            environment.merge(launchVariables) { _, new in new }
        }
        setIdentity(&environment)
        return environment
    }

    private static func setIdentity(_ environment: inout [String: String]) {
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Percolator"
    }
}
