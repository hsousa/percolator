import Foundation

/// How to start Claude Code for one agent: binary, flags, environment and working directory.
enum ClaudeLaunch {
    /// Structured mode: NDJSON in and out, partial messages, permission prompts answered by the daemon over stdio.
    static let baseArguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--include-partial-messages", "--permission-prompt-tool", "stdio",
    ]

    /// Claude session IDs are UUIDs; anything else is never put in argv or a transcript path.
    static func isValidSessionID(_ id: String) -> Bool {
        id.count == 36 && UUID(uuidString: id) != nil
    }

    /// Variables that make Claude think it is nested inside another Claude Code session.
    static let strippedVariables: Set<String> = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"]

    /// - Parameters:
    ///   - resume: true to continue `claudeSessionID` (`--resume`), false to start it (`--session-id`).
    ///   - baseEnvironment: the user's shell environment; config `env` then `agent.env` are layered on top.
    static func configuration(
        binary: URL,
        claudeSessionID: String,
        resume: Bool,
        config: ResolvedConfig,
        projectPath: String,
        workspace: URL,
        baseEnvironment: [String: String]
    ) -> ProcessConfiguration {
        var arguments = baseArguments
        // Repo-controlled values never reach argv unvalidated: an ID that isn't a UUID starts a fresh session.
        let validID = isValidSessionID(claudeSessionID)
        let sessionID = validID ? claudeSessionID : UUID().uuidString.lowercased()
        arguments += resume && validID ? ["--resume", sessionID] : ["--session-id", sessionID]
        // One argv element, so a model starting with "-" can't be read as a separate flag.
        if let model = config.agentModel { arguments += ["--model=\(model)"] }
        if let mode = config.permissionMode { arguments += ["--permission-mode", mode] }
        if let prompt = config.appendSystemPrompt { arguments += ["--append-system-prompt", prompt] }
        if let settings = config.claudeSettingsFile(forProjectAt: projectPath) { arguments += ["--settings", settings] }

        return ProcessConfiguration(
            executable: binary, arguments: arguments,
            environment: environment(base: baseEnvironment, config: config), currentDirectory: workspace
        )
    }

    /// The agent's environment: the shell's, minus nesting markers, with config `env` then `agent.env` on top.
    static func environment(base: [String: String], config: ResolvedConfig) -> [String: String] {
        var environment = base.filter { !strippedVariables.contains($0.key) }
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
}
