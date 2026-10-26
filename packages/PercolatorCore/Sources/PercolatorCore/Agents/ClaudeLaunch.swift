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
    ///   - resume: true to continue `claudeSessionID` (`--resume`), false to start it (`--session-id`).
    ///   - baseEnvironment: the user's shell environment; the account overlay, config `env` then `agent.env` are layered on top.
    ///   - accountOverlay: the session's account variables (`AccountEnvironment.overlay`), `[:]` for the default account.
    ///   - settings: the agent's resolved model, effort and permission mode (`AgentSettings.resolved`); nil resolves config's alone.
    static func configuration(
        binary: URL,
        claudeSessionID: String,
        resume: Bool,
        config: ResolvedConfig,
        settings: AgentSettings?,
        projectPath: String,
        workspace: URL,
        baseEnvironment: [String: String],
        accountOverlay: [String: String] = [:]
    ) -> ProcessConfiguration {
        var arguments = baseArguments
        // Repo-controlled values never reach argv unvalidated: an ID that isn't a UUID starts a fresh session.
        let validID = isValidSessionID(claudeSessionID)
        let sessionID = validID ? claudeSessionID : UUID().uuidString.lowercased()
        arguments += resume && validID ? ["--resume", sessionID] : ["--session-id", sessionID]
        arguments += configuredArguments(config: config, settings: settings, projectPath: projectPath)

        return ProcessConfiguration(
            executable: binary, arguments: arguments,
            environment: environment(base: baseEnvironment, config: config, accountOverlay: accountOverlay), currentDirectory: workspace
        )
    }

    /// Arguments for the Claude TUI in a hand-off terminal: resume the agent's conversation with the model, permission
    /// mode, system prompt and settings its structured runs use.
    static func terminalArguments(
        claudeSessionID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String
    ) -> [String] {
        ["--resume", claudeSessionID] + configuredArguments(config: config, settings: settings, projectPath: projectPath)
    }

    /// The flags every Claude launch gets, structured or in a terminal: the resolved settings, then config's own.
    private static func configuredArguments(config: ResolvedConfig, settings: AgentSettings?, projectPath: String) -> [String] {
        let settings = settings ?? AgentSettings.resolved(agent: nil, project: nil, config: config)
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
        if let prompt = config.appendSystemPrompt { arguments += ["--append-system-prompt", prompt] }
        if let settings = config.claudeSettingsFile(forProjectAt: projectPath) { arguments += ["--settings", settings] }
        return arguments
    }

    /// `word` in single quotes for a POSIX shell (an embedded `'` becomes `'\''`). Display only (`TerminalProgram`):
    /// nothing Percolator runs goes through a shell command line built from config.
    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
    /// Trust: `claude -p` reads the workspace's `.claude/settings.json` (hooks included) without Claude's own trust dialog,
    /// exactly as it does when run by hand in that folder. Adding a project to Percolator therefore means trusting what it
    /// commits under `.claude/`; Percolator doesn't filter it (`--setting-sources` would also drop the project's permission
    /// rules), and the per-project trust prompt (#37) is where a repo's other commands are gated.
    static func resolveBinary(configured: String?, environment: [String: String]) -> URL? {
        let fileManager = FileManager.default
        if let configured, !configured.isEmpty {
            let path = (configured as NSString).expandingTildeInPath
            return fileManager.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appending(path: "claude")
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

/// Where Claude Code keeps conversation transcripts: `<config>/projects/<folder>/<session-id>.jsonl`.
enum ClaudeTranscripts {
    /// `$CLAUDE_CONFIG_DIR`, else `~/.claude`, using the agent's environment.
    static func configDirectory(environment: [String: String]) -> URL {
        if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// Claude's folder name for a working directory: its real path with every character other than
    /// ASCII letters and digits replaced by "-".
    static func folderName(forWorkspace workspace: URL) -> String {
        String(workspace.canonicalized.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The transcript for `sessionID`, looked up in the workspace's folder first, then, with `searchAllFolders`, in every
    /// project folder (Claude shortens very long folder names, and a session may have started elsewhere). That scan reads
    /// the whole `projects` directory, so callers that know the session has never run pass false.
    static func find(sessionID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool = true) -> URL? {
        let projects = configDirectory(environment: environment).appending(path: "projects", directoryHint: .isDirectory)
        guard ClaudeLaunch.isValidSessionID(sessionID) else { return nil }
        let fileName = "\(sessionID).jsonl"
        let direct = projects.appending(path: folderName(forWorkspace: workspace)).appending(path: fileName)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: direct.path) { return direct }
        guard searchAllFolders else { return nil }
        let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appending(path: fileName) }.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Claude cuts a folder name longer than this and appends a hash.
    static let maxFolderNameLength = 200

    /// The workspace's own folder, else (only for a name Claude would have shortened) every folder starting with the first
    /// 200 characters of the name and a "-": that is where Claude puts a long path's transcripts. Unrelated folders are never listed.
    private static func transcriptFolders(in projects: URL, workspace: URL) -> [URL] {
        let name = folderName(forWorkspace: workspace)
        let exact = projects.appending(path: name, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: exact.path) || name.count <= maxFolderNameLength { return [exact] }
        let prefix = String(name.prefix(maxFolderNameLength)) + "-" // Claude appends "-<hash>"
        let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    /// The ids of the transcripts in the workspace's folder that were created (not merely written) at or after `since` and
    /// aren't in `excluding`: what a `/clear` or a fork inside the TUI leaves behind, but also any `claude` run by hand there
    /// meanwhile. A transcript created earlier and written since (another conversation resumed) is never one.
    static func created(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String] {
        let projects = configDirectory(environment: environment).appending(path: "projects", directoryHint: .isDirectory)
        let files = transcriptFolders(in: projects, workspace: workspace).flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.creationDateKey])) ?? []
        }
        return files.compactMap { url -> String? in
            guard url.pathExtension == "jsonl" else { return nil }
            let id = url.deletingPathExtension().lastPathComponent
            guard ClaudeLaunch.isValidSessionID(id), !excluding.contains(id),
                  let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  date >= since else { return nil }
            return id
        }
    }
}
