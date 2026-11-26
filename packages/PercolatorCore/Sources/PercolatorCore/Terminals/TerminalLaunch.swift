import Foundation

/// How to start a session's terminal: the shell's arguments and its environment.
enum TerminalLaunch {
    static let maxTerminalsPerSession = 16

    /// `-l -i`, plus `-c <command>` for a preset with a command.
    static func arguments(command: String?) -> [String] {
        var arguments = ["-l", "-i"]
        if let command { arguments += ["-c", command] }
        return arguments
    }

    /// The user's login-shell environment with config `env` on top, then the terminal identity, which always wins. Nothing
    /// from the daemon's own process environment is included.
    static func environment(base: [String: String], config: ResolvedConfig) -> [String: String] {
        var environment = base
        environment.merge(config.env) { _, new in new }
        setIdentity(&environment)
        return environment
    }

    private static func setIdentity(_ environment: inout [String: String]) {
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Percolator"
    }
}
