import Foundation
import PercolatorProtocol

/// Claude Code as an `AgentProvider`: every member forwards to the Claude type that owns it (`ClaudeLaunch`,
/// `ClaudeTranscripts`, `CatalogProbe`, `AccountEnvironment`, `AccountLoginService`, `AccountIdentityReader`,
/// `AuthFailureDetector`), so going through it changes nothing.
struct ClaudeProvider: AgentProvider {
    var id: ProviderID { .claude }

    /// Claude's modes (labels as the status bar words them) and effort levels, the `AgentSettings` lists the daemon
    /// validates against; what it supports is fixed, only `available` depends on the binary.
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        let available = resolveBinary(config: config, environment: environment) != nil
        let capabilities = ClaudeConnection().capabilities
        return ProviderInfo(
            id: id, displayName: "Claude", available: available, unavailableReason: available ? nil : missingBinaryMessage,
            permissionModes: AgentSettings.permissionModes.map { mode in
                ModeInfo(value: mode, label: Self.modeLabels[mode] ?? mode, dangerous: mode == "bypassPermissions")
            },
            effortLevels: AgentSettings.effortLevels,
            terminalHandoff: true, liveSettings: capabilities.liveSettings, backgroundTasks: capabilities.backgroundTasks,
            slashCommands: true, askQuestion: capabilities.askQuestion, cost: true, loginNeedsCode: true, usageWindows: true,
            usageURL: URL(string: "https://claude.ai/settings/usage"), icon: "claude"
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

    // The protocol's parameters (`AgentProvider.launch`).
    // swiftlint:disable function_parameter_count
    /// `ClaudeLaunch.configuration`, `conversationID` being Claude's session id.
    func launch(
        binary: URL, conversationID: String, resume: Bool, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String]
    ) -> ProcessConfiguration {
        ClaudeLaunch.configuration(
            binary: binary, conversationID: conversationID, resume: resume, config: config, settings: settings,
            projectPath: projectPath, workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay
        )
    }
    // swiftlint:enable function_parameter_count

    func makeConnection() -> any ProviderConnection { ClaudeConnection() }

    /// `ClaudeLaunch.isValidSessionID`: a UUID.
    func isValidConversationID(_ id: String) -> Bool {
        ClaudeLaunch.isValidSessionID(id)
    }

    // MARK: Hand-off

    /// `claude --resume <id>` with `ClaudeLaunch.terminalArguments`; nil for an id that isn't a UUID.
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        accountOverlay: [String: String]
    ) -> TerminalProgram? {
        guard isValidConversationID(conversationID) else { return nil }
        let arguments = ClaudeLaunch.terminalArguments(conversationID: conversationID, config: config, settings: settings, projectPath: projectPath)
        return TerminalProgram(executable: binary, arguments: arguments, accountOverlay: accountOverlay, strippedVariables: strippedVariables)
    }

    // MARK: Transcripts

    /// `ClaudeTranscripts.find`.
    func locateTranscript(conversationID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool) -> URL? {
        ClaudeTranscripts.find(sessionID: conversationID, workspace: workspace, environment: environment, searchAllFolders: searchAllFolders)
    }

    /// `ClaudeTranscripts.created`.
    func createdTranscripts(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String] {
        ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: excluding)
    }

    /// A `ClaudeAdapter` in transcript mode.
    func makeTranscriptDecoder() -> any TranscriptDecoder { ClaudeTranscriptDecoder() }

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

/// `ClaudeAdapter(mode: .transcript)` as a `TranscriptDecoder`: the events of each line, plus what the transcript shows
/// of the session and the context.
struct ClaudeTranscriptDecoder: TranscriptDecoder {
    private var adapter = ClaudeAdapter(mode: .transcript)

    mutating func decode(line: Data) -> (events: [AgentEvent], timestamp: Date?) {
        let (outputs, timestamp) = adapter.decodeTranscriptLine(line)
        let events = outputs.compactMap { output -> AgentEvent? in
            if case let .event(event) = output { return event }
            return nil
        }
        return (events, timestamp)
    }

    var sessionInfo: AgentSessionInfo? { adapter.transcriptSessionInfo }
    var contextUsage: Int? { adapter.transcriptContextUsage }
}
