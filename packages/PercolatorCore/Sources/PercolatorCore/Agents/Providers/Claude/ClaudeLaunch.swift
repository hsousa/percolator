import Foundation
import PercolatorProtocol

/// How to start Claude Code for one agent: binary, flags, environment and working directory.
enum ClaudeLaunch {
    /// NDJSON in and out: what any structured `claude -p` needs (the catalog probe runs with these alone).
    static let streamArguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    /// Structured mode: NDJSON in and out, partial messages, permission prompts answered by the daemon over stdio.
    static let baseArguments = streamArguments + ["--include-partial-messages", "--permission-prompt-tool", "stdio"]

    /// Claude session IDs are UUIDs; anything else is never put in argv or a transcript path.
    static func isValidSessionID(_ id: String) -> Bool {
        id.count == 36 && UUID(uuidString: id) != nil
    }

    /// Variables that make Claude think it is nested inside another Claude Code session.
    static let strippedVariables: Set<String> = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"]

    /// - Parameters:
    ///   - resume: true to continue `conversationID` (`--resume`), false to start it (`--session-id`).
    ///   - baseEnvironment: the user's shell environment; the account overlay, config `env` then `agent.env` are layered on top.
    ///   - accountOverlay: the session's account variables (`AccountEnvironment.overlay`), `[:]` for the default account.
    ///   - settings: the agent's resolved model, effort and permission mode (`AgentSettings.resolved`); nil resolves config's alone.
    static func configuration(
        binary: URL,
        conversationID: String,
        resume: Bool,
        config: ResolvedConfig,
        settings: AgentSettings?,
        projectPath: String,
        workspace: URL,
        baseEnvironment: [String: String],
        accountOverlay: [String: String] = [:],
        mcp: ClaudeMcpConfig? = nil
    ) -> ProcessConfiguration {
        var arguments = baseArguments
        // Repo-controlled values never reach argv unvalidated: an ID that isn't a UUID starts a fresh session.
        let validID = isValidSessionID(conversationID)
        let sessionID = validID ? conversationID : UUID().uuidString.lowercased()
        arguments += resume && validID ? ["--resume", sessionID] : ["--session-id", sessionID]
        arguments += configuredArguments(config: config, settings: settings, projectPath: projectPath, workspace: workspace, mcp: mcp)

        return ProcessConfiguration(
            executable: binary, arguments: arguments,
            environment: environment(base: baseEnvironment, config: config, accountOverlay: accountOverlay), currentDirectory: workspace
        )
    }

    /// Arguments for the Claude TUI in a hand-off terminal: resume the agent's conversation with the model, permission
    /// mode, system prompt and settings its structured runs use.
    static func terminalArguments(
        conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        mcp: ClaudeMcpConfig? = nil
    ) -> [String] {
        ["--resume", conversationID]
            + configuredArguments(config: config, settings: settings, projectPath: projectPath, workspace: workspace, mcp: mcp)
    }

    /// What `--append-system-prompt` says: config's `appendSystemPrompt` first, then the MCP server's hint; nil when neither.
    static func appendedSystemPrompt(user: String?, hint: String?) -> String? {
        guard let hint else { return user }
        guard let user, !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return hint }
        return user + "\n\n" + hint
    }

    /// The flags every Claude launch gets, structured or in a terminal: the resolved settings, then config's own.
    private static func configuredArguments(
        config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL, mcp: ClaudeMcpConfig?
    ) -> [String] {
        let settings = settings ?? AgentSettings.resolved(agent: nil, config: config, provider: nil)
        var arguments: [String] = []
        // One argv element, so a model starting with "-" can't be read as a separate flag.
        if let model = settings.model { arguments += ["--model=\(model)"] }
        // A stored effort is one of `AgentSettings.effortLevels` (validated before it is stored).
        if let effort = settings.effort { arguments += ["--effort", effort] }
        if let mode = settings.permissionMode {
            arguments += ["--permission-mode", mode]
            // Only bypassPermissions needs the CLI's opt-in; no other mode gets it.
            if mode == "bypassPermissions" { arguments += ["--allow-dangerously-skip-permissions"] }
        }
        // One flag, the person's text first: the hint joins it, never replaces it.
        if let prompt = appendedSystemPrompt(user: config.appendSystemPrompt, hint: mcp?.hint) { arguments += ["--append-system-prompt", prompt] }
        if let mcp { arguments += ["--mcp-config", mcp.file.path] }
        if let settings = config.claudeSettingsFile(forProjectAt: projectPath) { arguments += ["--settings", settings] }
        arguments += settingSourcesArguments(config: config, workspace: workspace)
        return arguments
    }

    /// `--setting-sources user` unless the workspace's `.claude/settings.json` and `.mcp.json` are none or exactly the ones the
    /// person approved for the project (#518, ADR 0007): `claude -p` has no trust dialog, so an unapproved repo's hooks, `env`
    /// and permissions would otherwise run. Judged on the workspace itself, so a worktree whose branch carries other files is
    /// untrusted even when the project root is trusted.
    static func settingSourcesArguments(config: ResolvedConfig, workspace: URL) -> [String] {
        let current = ClaudeProjectFiles.items(root: workspace)
        // A link, oversized or unreadable file has no content hash: its item never changes with what Claude would load, so
        // it can't be approved.
        let approved = current.allSatisfy(ClaudeProjectFiles.isHashed) && current == config.approvedClaudeProjectFiles
        return current.isEmpty || approved ? [] : ["--setting-sources", "user"]
    }

    /// Set unless something above them says otherwise. Headless `claude -p` only offers TaskCreate/TaskUpdate/TaskList
    /// (what the task strip reads) with `CLAUDE_CODE_ENABLE_TODO_TOOLS` on; the interactive CLI always has them.
    static let defaultVariables = ["CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"]

    /// The agent's environment: the defaults, then the shell's, minus nesting markers, with the account overlay, config `env` then `agent.env`
    /// on top (so config can still override what the account sets).
    static func environment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String] = [:]) -> [String: String] {
        var environment = defaultVariables
        environment.merge(base.filter { !strippedVariables.contains($0.key) }) { _, new in new }
        environment.merge(accountOverlay) { _, new in new }
        environment.merge(config.env) { _, new in new }
        environment.merge(config.agentEnv) { _, new in new }
        return environment
    }

    /// `claude.binaryPath` when set, else the first `claude` on `environment`'s PATH. Callers pass the agent's own
    /// environment (the shell's with trusted config `env` and `agent.env` on top), so a `PATH` set in config is what is searched.
    ///
    /// Trust: `claude -p` reads the workspace's `.claude/settings.json` (hooks included) without Claude's own trust dialog.
    /// Percolator gates it: until the person approves the project's `.claude/settings.json` and `.mcp.json` (project trust,
    /// #37), a launch passes `--setting-sources user` (`settingSourcesArguments`, #518).
    static func resolveBinary(configured: String?, environment: [String: String]) -> URL? {
        if let configured, !configured.isEmpty {
            let path = (configured as NSString).expandingTildeInPath
            return ProviderSearchPath.isRunnableFile(path) ? URL(fileURLWithPath: path) : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appending(path: "claude")
            if ProviderSearchPath.isRunnableFile(candidate.path) { return candidate }
        }
        return nil
    }
}
