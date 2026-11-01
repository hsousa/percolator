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

    init(_ id: ProviderID) {
        self.id = id
    }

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

    // The protocol's parameters.
    // swiftlint:disable:next function_parameter_count
    func launch(
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String]
    ) -> ProcessConfiguration {
        claude.launch(
            binary: binary, conversation: conversation, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay
        )
    }

    func makeConnection() -> any ProviderConnection { claude.makeConnection() }
    func isValidConversationID(_ id: String) -> Bool { claude.isValidConversationID(id) }
    var mintsConversationID: Bool { claude.mintsConversationID }
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        accountOverlay: [String: String]
    ) -> TerminalProgram? {
        claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, accountOverlay: accountOverlay
        )
    }

    var historyByteBudget: Int { claude.historyByteBudget }
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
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

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        claude.probeConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? { nil }
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        try await claude.accountOverlay(for: account, store: store)
    }

    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        claude.clearingInheritedAccount(environment, accountsRoot: accountsRoot)
    }

    var strippedVariables: Set<String> { claude.strippedVariables }
    var authStatusArguments: [String] { claude.authStatusArguments }
    func authStatus(_ data: Data) -> AccountAuthStatus { claude.authStatus(data) }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { claude.identity(fromConfigDirectory: directory) }
}
