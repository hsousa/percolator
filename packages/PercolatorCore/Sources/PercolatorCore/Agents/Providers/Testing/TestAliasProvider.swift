import Foundation
import PercolatorProtocol

/// DEBUG-only `PERCOLATOR_TEST_PROVIDERS` (UI tests): a comma list of provider ids, each registered as a Claude-backed
/// `TestAliasProvider` next to Claude, so a UI test has a second provider without a second CLI. Ignored in Release.
/// An entry is dropped when it isn't a safe directory name (`[a-z0-9][a-z0-9_-]*`, at most 32 characters), is `claude`
/// or repeats an earlier one.
public enum TestProviderSwitch {
    public static func ids(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild
    ) -> [ProviderID] {
        guard debug, let raw = environment["PERCOLATOR_TEST_PROVIDERS"] else { return [] }
        var seen: Set<String> = [ProviderID.claude.rawValue]
        var ids: [ProviderID] = []
        for part in raw.split(separator: ",", omittingEmptySubsequences: true) {
            let token = part.trimmingCharacters(in: .whitespaces)
            guard token.count <= 32, token.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil,
                  seen.insert(token).inserted else { continue }
            ids.append(ProviderID(token))
        }
        return ids
    }
}

/// Claude under another id, offering a Codex-like capability set (no hand-off, live settings, tasks, slash commands,
/// questions, cost or usage windows): the second provider of UI tests. Launch and everything else is Claude's, so the
/// harness's stub `claude` serves it.
struct TestAliasProvider: AgentProvider {
    let id: ProviderID
    private let claude = ClaudeProvider()
    /// Where its sign-ins keep their `BROWSER` capture dirs (the daemon's `PercolatorPaths.loginScratchRoot`).
    private let loginScratch: URL

    init(_ id: ProviderID, loginScratch: URL) {
        self.id = id
        self.loginScratch = loginScratch
    }

    func touchedPaths(in use: ToolUse) -> [String] { claude.touchedPaths(in: use) }

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        ProviderInfo(
            id: id, displayName: id.rawValue.prefix(1).uppercased() + id.rawValue.dropFirst(), available: true,
            permissionModes: [
                ModeInfo(value: "read-only", label: "Read only"), ModeInfo(value: "auto", label: "Auto"),
                ModeInfo(value: "full-access", label: "Full access", dangerous: true),
            ],
            effortLevels: ["low", "high"],
            icon: id.rawValue == "codex" ? "codex" : nil
        )
    }

    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        claude.resolveBinary(config: config, environment: environment)
    }

    var missingBinaryMessage: String { claude.missingBinaryMessage }
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        claude.launchEnvironment(base: base, config: config, accountOverlay: accountOverlay)
    }

    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        claude.launch(
            binary: binary, conversation: conversation, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func makeConnection() -> any ProviderConnection { claude.makeConnection() }
    func isValidConversationID(_ id: String) -> Bool { claude.isValidConversationID(id) }
    var mintsConversationID: Bool { claude.mintsConversationID }
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, workspace: workspace,
            accountOverlay: accountOverlay, mcp: mcp
        )
    }

    var historyByteBudget: Int { claude.historyByteBudget }
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
    }

    func rebuildRecentHistory(conversationID: String, context: HistoryContext, byteBudget: Int, recentBytes: Int) async -> RebuiltHistory? {
        await claude.rebuildRecentHistory(conversationID: conversationID, context: context, byteBudget: byteBudget, recentBytes: recentBytes)
    }

    func rebuildOlderHistory(conversationID: String, context: HistoryContext, older: OlderHistory) async -> RebuiltHistory? {
        await claude.rebuildOlderHistory(conversationID: conversationID, context: context, older: older)
    }

    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
    }

    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        await claude.conversationsCreated(since: since, excluding: excluding, context: context)
    }

    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        await claude.hasConversation(conversationID, context: context, searchAllFolders: searchAllFolders)
    }

    func relocateConversation(_ conversationID: String, context: HistoryContext) async {
        await claude.relocateConversation(conversationID, context: context)
    }

    func titleConversation(_ conversationID: String, title: String, context: HistoryContext) async {
        await claude.titleConversation(conversationID, title: title, context: context)
    }

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        claude.probeConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? { nil }
    /// Claude's variables over a Claude layout of the account's directory: the directory as the credential store and its
    /// `config/` (created, empty) as `CLAUDE_CONFIG_DIR`. Never Claude's own overlay, which lays an account of this id
    /// out as that provider's (a "codex" account's root is a `CODEX_HOME`). `[:]` for nil or the default account;
    /// `accountUnavailable` for an account the store doesn't have.
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        try await Self.overlay(for: account, store: store)
    }

    static func overlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        guard let id = account, id != Account.defaultID else { return [:] }
        guard await store.account(id) != nil else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) no longer exists.")
        }
        let config = await store.configDirectory(id)
        do {
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id)'s directory can't be prepared: \(error.localizedDescription)")
        }
        return [
            AccountEnvironment.credentialVariable: await store.credentialDirectory(id).path, AccountEnvironment.configVariable: config.path,
        ]
    }

    /// Claude's browser sign-in under `overlay(for:store:)`, so Add Account for this provider signs in.
    func makeAccountLogin(
        store: AccountStore, launch: @escaping AccountLoginLaunch, registry: ProcessGroupRegistry
    ) -> (any AccountLoginRunning)? {
        AccountLoginService(
            store: store, binary: { await launch().binary }, environment: { await launch().environment }, registry: registry,
            scratchDirectory: loginScratch, overlay: { try await Self.overlay(for: $0, store: $1) }
        )
    }

    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        claude.clearingInheritedAccount(environment, accountsRoot: accountsRoot)
    }

    var strippedVariables: Set<String> { claude.strippedVariables }
    var authStatusArguments: [String] { claude.authStatusArguments }
    func authStatus(_ data: Data) -> AccountAuthStatus { claude.authStatus(data) }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { claude.identity(fromConfigDirectory: directory) }
}
