import Foundation
import PercolatorProtocol

/// Claude Code as an `AgentProvider`: every member forwards to the Claude type that owns it (`ClaudeLaunch`,
/// `ClaudeTranscripts`, `CatalogProbe`, `AccountEnvironment`, `AccountLoginService`, `AccountIdentityReader`,
/// `AuthFailureDetector`), so going through it changes nothing.
struct ClaudeProvider: AgentProvider {
    var id: ProviderID { .claude }

    /// Read, Write, Edit and MultiEdit's `file_path`; NotebookEdit's `notebook_path`; a percolator `workspace_open kind:file`
    /// call's `path` (`mcp__<server>__<tool>`, #478) (ADR 0004).
    func touchedPaths(in use: ToolUse) -> [String] {
        switch use.name {
        case "Read", "Write", "Edit", "MultiEdit": return use.input["file_path"]?.stringValue.map { [$0] } ?? []
        case "NotebookEdit": return use.input["notebook_path"]?.stringValue.map { [$0] } ?? []
        default:
            let prefix = "mcp__\(McpServerLaunch.defaultServerName)__"
            guard use.name.hasPrefix(prefix) else { return [] }
            let tool = String(use.name.dropFirst(prefix.count))
            return McpServerLaunch.openedFile(server: McpServerLaunch.defaultServerName, tool: tool, arguments: use.input).map { [$0] } ?? []
        }
    }

    @concurrent func prepareAttachments(_ attachments: [ResolvedAttachment]) async -> [ResolvedAttachment] {
        let limits = ImageNormalizer.Limits.claude(imageCount: attachments.filter { $0.info.kind == .image }.count)
        return attachments.map { attachment in
            guard attachment.info.kind == .image else { return attachment }
            var prepared = attachment
            prepared.image = ImageNormalizer.encode(attachment.path, limits: limits).map { .inline(mediaType: $0.mediaType, data: $0.data) } ?? .unavailable
            return prepared
        }
    }

    /// Claude's modes (labels as the status bar words them) and effort levels, the `AgentSettings` lists the daemon
    /// validates against; what it supports is fixed, only `available` depends on the binary.
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        let available = resolveBinary(config: config, environment: environment) != nil
        let capabilities = ClaudeConnection().capabilities
        return ProviderInfo(
            id: id, displayName: "Claude", available: available, unavailableReason: available ? nil : missingBinaryMessage,
            unavailableKind: available ? nil : .notFound,
            searchedPath: available ? nil : ProviderSearchPath.searched(configured: config.claudeBinaryPath, environment: environment),
            permissionModes: AgentSettings.permissionModes.map { mode in
                ModeInfo(value: mode, label: Self.modeLabels[mode] ?? mode, dangerous: mode == "bypassPermissions")
            },
            effortLevels: AgentSettings.effortLevels,
            terminalHandoff: true, liveSettings: capabilities.liveSettings, backgroundTasks: capabilities.backgroundTasks,
            slashCommands: true, askQuestion: capabilities.askQuestion, cost: true, loginNeedsCode: true, usageWindows: true,
            usageURL: URL(string: "https://claude.ai/settings/usage"), icon: "claude", fork: true
        )
    }

    private static let modeLabels = [
        "manual": "Manual", "acceptEdits": "Accept edits", "plan": "Plan", "auto": "Auto", "bypassPermissions": "Bypass permissions",
        "dontAsk": "Don't ask",
    ]

    // MARK: Launch

    /// `ClaudeLaunch.resolveBinary` with `claude.binaryPath`.
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: environment)
    }

    var missingBinaryMessage: String { "Can't find claude; set claude.binaryPath in ~/.percolator/config.json" }

    /// `ClaudeLaunch.environment`.
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        ClaudeLaunch.environment(base: base, config: config, accountOverlay: accountOverlay)
    }

    /// `ClaudeLaunch.configuration`, the conversation id being Claude's session id.
    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        let conversationID: String
        let resume: Bool
        switch conversation {
        case .new(let id?):
            (conversationID, resume) = (id, false)
        case .new(nil):
            // Unreachable: Claude names no conversation itself (`mintsConversationID`), so the daemon always mints the id
            // first. Still a fresh one in a release build rather than no `--session-id`.
            assertionFailure("Claude launched without a conversation id")
            (conversationID, resume) = (UUID().uuidString.lowercased(), false)
        case .resume(let id):
            (conversationID, resume) = (id, true)
        }
        return ClaudeLaunch.configuration(
            binary: binary, conversationID: conversationID, resume: resume, config: config, settings: settings,
            projectPath: projectPath, workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay,
            mcp: mcp.flatMap(ClaudeMcpConfig.write)
        )
    }

    func makeConnection() -> any ProviderConnection { ClaudeConnection() }

    /// The daemon names Claude's sessions (`--session-id`).
    var mintsConversationID: Bool { true }

    /// Claude Code's own idle compaction runs only in interactive sessions, so the daemon sends `/compact` itself (#449).
    var idleCompactionPrompt: String? { "/compact" }

    func cliDefaultsFiles(environment: [String: String]) -> [URL] { [ClaudeCLIDefaults.settingsFile(environment: environment)] }

    /// One `<system-reminder>` element: the transcript rebuild shows it as the continuation notice (`ClaudeAdapter.injectedNotice`).
    func continuationPrompt(_ body: String) -> String { "<system-reminder>\n\(body)\n</system-reminder>" }

    /// `ClaudeLaunch.isValidSessionID`: a UUID.
    func isValidConversationID(_ id: String) -> Bool {
        ClaudeLaunch.isValidSessionID(id)
    }

    // MARK: Hand-off

    /// `claude --resume <id>` with `ClaudeLaunch.terminalArguments`; nil for an id that isn't a UUID.
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        guard isValidConversationID(conversationID) else { return nil }
        let arguments = ClaudeLaunch.terminalArguments(
            conversationID: conversationID, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, mcp: mcp.flatMap(ClaudeMcpConfig.write)
        )
        return TerminalProgram(executable: binary, arguments: arguments, accountOverlay: accountOverlay, strippedVariables: strippedVariables)
    }

    // MARK: History

    /// The tail of the transcript `ClaudeTranscripts.find` finds (any folder), decoded by `ClaudeTranscripts.history`.
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        guard let url = ClaudeTranscripts.find(sessionID: conversationID, workspace: context.workspace, environment: context.environment) else {
            return nil
        }
        return ClaudeTranscripts.history(from: ClaudeTranscripts.readTail(of: url, limit: byteBudget))
    }

    /// `ClaudeTranscripts.readRecent`'s newest part, decoded; its `older` range for `rebuildOlderHistory`.
    func rebuildRecentHistory(conversationID: String, context: HistoryContext, byteBudget: Int, recentBytes: Int) async -> RebuiltHistory? {
        guard let url = ClaudeTranscripts.find(sessionID: conversationID, workspace: context.workspace, environment: context.environment) else {
            return nil
        }
        let (recent, older) = ClaudeTranscripts.readRecent(of: url, limit: byteBudget, recent: recentBytes)
        var history = ClaudeTranscripts.history(from: recent)
        history.older = older
        return history
    }

    /// The lines `older` names (`ClaudeTranscripts.readOlder`), decoded with a fresh decoder: the range starts at a real
    /// prompt's turn boundary on the newer side, so nothing the newer part decoded depends on it.
    func rebuildOlderHistory(conversationID: String, context: HistoryContext, older: OlderHistory) async -> RebuiltHistory? {
        guard let url = ClaudeTranscripts.find(sessionID: conversationID, workspace: context.workspace, environment: context.environment),
              let lines = ClaudeTranscripts.readOlder(of: url, older) else { return nil }
        return ClaudeTranscripts.history(from: lines)
    }

    /// A `TranscriptTail` over the transcript `ClaudeTranscripts.find` finds (looked up again on every poll: the TUI may
    /// create it after the hand-off starts).
    /// What Claude read before the budget was per provider.
    var historyByteBudget: Int { ClaudeTranscripts.readLimit }
    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        let (workspace, environment) = (context.workspace, context.environment)
        return TranscriptTail(
            locate: { ClaudeTranscripts.find(sessionID: conversationID, workspace: workspace, environment: environment) },
            interval: interval, publish: publish
        )
    }

    /// `ClaudeTranscripts.created`.
    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        ClaudeTranscripts.created(in: context.workspace, environment: context.environment, since: since, excluding: excluding)
    }

    /// Whether `ClaudeTranscripts.find` finds the transcript.
    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        ClaudeTranscripts.find(
            sessionID: conversationID, workspace: context.workspace, environment: context.environment, searchAllFolders: searchAllFolders
        ) != nil
    }

    /// `ClaudeTranscripts.relocate`: `--resume` looks in the cwd's project folder.
    func relocateConversation(_ conversationID: String, context: HistoryContext) async {
        ClaudeTranscripts.relocate(sessionID: conversationID, to: context.workspace, environment: context.environment)
    }

    /// `ClaudeTranscriptTitle.ensure` on the transcript in the workspace's folder (the one `--resume` reads), off the pool.
    func titleConversation(_ conversationID: String, title: String, context: HistoryContext) async {
        await BlockingIO.runToCompletion {
            guard let url = ClaudeTranscripts.find(
                sessionID: conversationID, workspace: context.workspace, environment: context.environment, searchAllFolders: false
            ) else { return }
            ClaudeTranscriptTitle.ensure(title, sessionID: conversationID, transcript: url)
        }
    }

    // MARK: Fork

    /// `ClaudeTranscriptFork` on the first source whose transcript (`ClaudeTranscripts.find`) holds the reply, written
    /// under the same account's config dir.
    func forkConversation(
        from sources: [ConversationForkSource], messageID: String, into destination: ConversationForkDestination, context: HistoryContext
    ) async throws -> ConversationFork {
        let target = ClaudeTranscriptFork.Destination(
            sessionID: destination.conversationID, cwd: destination.workspace, branch: destination.branch,
            configDirectory: ClaudeTranscripts.configDirectory(environment: context.environment)
        )
        for source in sources {
            guard let url = ClaudeTranscripts.find(sessionID: source.conversationID, workspace: context.workspace, environment: context.environment) else {
                continue
            }
            do {
                let written = try ClaudeTranscriptFork.forked(source: url, messageID: messageID, turnOpen: source.turnOpen, destination: target)
                return ConversationFork(file: written.url, sourceConversationID: source.conversationID, turnResults: written.turnResults)
            } catch ClaudeTranscriptFork.Failure.messageNotFound, ClaudeTranscriptFork.Failure.unreadable {
                continue
            } catch ClaudeTranscriptFork.Failure.turnOpen {
                throw ProtocolError(code: .forkPointNotFound, message: "That reply's turn is still running")
            } catch {
                throw ProtocolError(code: .internalError, message: "Couldn't write the forked conversation: \(error.localizedDescription)")
            }
        }
        throw ProtocolError(code: .forkPointNotFound, message: "None of this agent's conversations holds that reply")
    }

    // MARK: Catalog probe

    /// `CatalogProbe.configuration`.
    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        CatalogProbe.configuration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    /// `CatalogProbe.run`.
    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await CatalogProbe(timeout: timeout, registry: registry).run(configuration)
    }

    /// `CatalogProbe.projectConfiguration`.
    func projectProbeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], project: URL
    ) -> ProcessConfiguration? {
        CatalogProbe.projectConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, project: project)
    }

    /// `CatalogProbe.run`, `initialize` only.
    func probeCommands(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await CatalogProbe(timeout: timeout, registry: registry).run(configuration, commandsOnly: true)
    }

    // MARK: Naming

    /// Haiku: Claude's cheapest model, whatever the catalog says.
    func namingModel(catalog: [ModelInfo]) -> String? { "haiku" }

    /// `ClaudeNameOneShot.generate`.
    func generateName(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> GeneratedName? {
        await ClaudeNameOneShot.generate(request, timeout: timeout, registry: registry)
    }

    // MARK: Accounts

    /// `AccountEnvironment.overlay`: `CLAUDE_CONFIG_DIR` and `CLAUDE_SECURESTORAGE_CONFIG_DIR`.
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        try await AccountEnvironment.overlay(for: account, store: store)
    }

    /// `AccountEnvironment.clearingInherited`.
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        AccountEnvironment.clearingInherited(environment, accountsRoot: accountsRoot)
    }

    /// `ClaudeLaunch.strippedVariables`.
    var strippedVariables: Set<String> { ClaudeLaunch.strippedVariables }

    /// `claude auth status --json`.
    var authStatusArguments: [String] { ["auth", "status", "--json"] }

    /// `AccountIdentityReader.authStatus`.
    func authStatus(_ data: Data) -> AccountAuthStatus {
        AccountIdentityReader.authStatus(data)
    }

    /// `AccountIdentityReader.fromConfigFile`: `<directory>/.claude.json`'s `oauthAccount`.
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? {
        AccountIdentityReader.fromConfigFile(directory)
    }
}
