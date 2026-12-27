import Foundation
import PercolatorProtocol

/// How to start Claude Code for one agent: binary, flags, environment and working directory.
enum ClaudeLaunch {
    /// NDJSON in and out: what any structured `claude` needs (the catalog probe runs with these alone). Never `-p` (#1642):
    /// `--bare`, without the subscription login, is to become its default. Claude is non-interactive whenever stdout isn't a
    /// terminal (its `--help`), and the Agent SDK launches it this way too.
    static let streamArguments = ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    /// Structured mode: NDJSON in and out, partial messages, permission prompts answered by the daemon over stdio.
    /// `--thinking-display summarized` (#1291): every thought carries a short summary; Claude Code's default ("updates")
    /// leaves most empty. ("highlights" is refused outside sessions Anthropic hosts.)
    static let baseArguments = streamArguments + [
        "--include-partial-messages", "--permission-prompt-tool", "stdio", "--thinking-display", "summarized",
    ]

    /// Claude session IDs are UUIDs; anything else is never put in argv or a transcript path.
    static func isValidSessionID(_ id: String) -> Bool {
        id.count == 36 && UUID(uuidString: id) != nil
    }

    /// Where builds queue (#1008): Claude's longest Bash timeout = xcslot's default max wait (3600 s), so a queued run is
    /// not killed by the tool while it waits. Claude's default timeout stays (a hung other command still ends soon).
    static let bashMaxTimeoutVariable = "BASH_MAX_TIMEOUT_MS"
    static let queueTimeoutMilliseconds = "3600000"
    /// Appended to the system prompt where builds queue.
    static let queueHint = """
        Builds and tests here (xcodebuild, swift build/test) wait machine-wide for a slot (xcslot) and can queue for up to \
        an hour. Run them with a Bash timeout of up to 3600000 ms or in the background, and never kill and rerun a queued \
        one: a rerun of the same command within 10 minutes keeps its place in the queue.
        """

    /// Whether builds launched with `environment` go through the xcslot shims: `DaemonShims` set the shims dir. Not the
    /// PATH order: a PATH from config replaces the shimmed one, but the zsh wrapper puts the dir back first in every
    /// shell the Bash tool starts.
    static func queuesBuilds(_ environment: [String: String]) -> Bool { !(environment[ZshWrapper.shimsKey] ?? "").isEmpty }

    /// Variables that make Claude think it is nested inside another Claude Code session.
    static let strippedVariables: Set<String> = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"]

    /// - Parameters:
    ///   - resume: true to continue `conversationID` (`--resume`), false to start it (`--session-id`).
    ///   - baseEnvironment: the user's shell environment; the account overlay, config `env` then `agent.env` are layered on top.
    ///   - accountOverlay: the session's account variables (`AccountEnvironment.overlay`), the System home for the default account.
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
        var environment = environment(base: baseEnvironment, config: config, accountOverlay: accountOverlay)
        let queues = queuesBuilds(environment)
        // The person's own value (shell, account, config) wins.
        if queues, environment[bashMaxTimeoutVariable] == nil { environment[bashMaxTimeoutVariable] = queueTimeoutMilliseconds }
        arguments += configuredArguments(
            config: config, settings: settings, projectPath: projectPath, workspace: workspace, mcp: mcp, queueHint: queues ? queueHint : nil
        )

        return ProcessConfiguration(executable: binary, arguments: arguments, environment: environment, currentDirectory: workspace)
    }

    /// What `--append-system-prompt` says: config's `appendSystemPrompt` first, then the hints (MCP tools, build queue)
    /// in order; nil when none.
    static func appendedSystemPrompt(user: String?, hints: [String]) -> String? {
        guard !hints.isEmpty else { return user }
        let user = user.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        return ([user].compactMap(\.self) + hints).joined(separator: "\n\n")
    }

    /// The flags every Claude launch gets: the resolved settings, then config's own.
    private static func configuredArguments(
        config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL, mcp: ClaudeMcpConfig?, queueHint: String?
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
        let hints = [mcp?.hint, queueHint].compactMap(\.self)
        if let prompt = appendedSystemPrompt(user: config.appendSystemPrompt, hints: hints) { arguments += ["--append-system-prompt", prompt] }
        // Never without our file: the rules would then pre-allow whatever other server has the name.
        if let mcp { arguments += ["--mcp-config", mcp.file.path, mcp.allowedToolsArgument] }
        if let settings = config.claudeSettingsFile(forProjectAt: projectPath) { arguments += ["--settings", settings] }
        arguments += settingSourcesArguments(config: config, workspace: workspace)
        return arguments
    }

    /// `--setting-sources user` unless the workspace's `.claude/settings.json` and `.mcp.json` are none or exactly the ones the
    /// person approved for the project (#518, ADR 0007): a non-interactive `claude` has no trust dialog, so an unapproved repo's hooks, `env`
    /// and permissions would otherwise run. Judged on the workspace itself, so a worktree whose branch carries other files is
    /// untrusted even when the project root is trusted.
    static func settingSourcesArguments(config: ResolvedConfig, workspace: URL) -> [String] {
        let current = ClaudeProjectFiles.items(root: workspace)
        // A link, oversized or unreadable file has no content hash: its item never changes with what Claude would load, so
        // it can't be approved.
        let approved = current.allSatisfy(ClaudeProjectFiles.isHashed) && current == config.approvedClaudeProjectFiles
        return current.isEmpty || approved ? [] : ["--setting-sources", "user"]
    }

    /// Set unless something above them says otherwise. A non-interactive `claude` only offers TaskCreate/TaskUpdate/TaskList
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
    /// Trust: a non-interactive `claude` reads the workspace's `.claude/settings.json` (hooks included) without Claude's own trust dialog.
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
