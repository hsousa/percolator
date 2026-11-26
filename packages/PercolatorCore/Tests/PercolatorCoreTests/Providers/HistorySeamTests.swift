import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What a `HistoryStubProvider` answers for a conversation's history.
private enum HistoryAnswer: Sendable {
    /// Claude's own answer (the transcript FakeClaude's fixture points at).
    case claude
    case fixed(RebuiltHistory?)
}

/// Claude for launching and resuming; its rebuilt history is the test's.
private struct HistoryStubProvider: AgentProvider {
    var history: HistoryAnswer = .claude
    private let claude = ClaudeProvider()

    var id: ProviderID { .claude }
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        await claude.info(config: config, environment: environment)
    }
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? { claude.resolveBinary(config: config, environment: environment) }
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
    var mintsConversationID: Bool { true }
    var historyByteBudget: Int { claude.historyByteBudget }

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        switch history {
        case .claude: await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
        case .fixed(let answer): answer
        }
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

/// The supervisor's side of the history seam (`AgentProvider.rebuildHistory`), with a
/// provider whose history is the test's.
@Suite(.timeLimit(.minutes(1))) struct HistorySeamTests {
    private static func turnResults(_ conversation: Conversation) -> [TurnResult] {
        conversation.items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
    }

    @Test func claudeReadsUpToThirtyTwoMiBOfHistoryAndCodexOneConversationWindow() {
        #expect(ClaudeProvider().historyByteBudget == 32 * 1024 * 1024)
        #expect(CodexProvider().historyByteBudget == ConversationWindow.byteBudget)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderWithNoHistoryLeavesTheConversationEmpty() async throws {
        var provider = HistoryStubProvider()
        provider.history = .fixed(nil)
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        // A transcript Claude would have read.
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        try Data(lines.utf8).write(to: f.transcriptURL(for: idle.claudeID))
        #expect(await f.agents.evictIdleConversations() == [idle.agent])

        let (snapshot, _) = try await f.agents.subscribe(idle.agent)
        #expect(snapshot.conversation.items.isEmpty)
        #expect(await f.store.session(idle.session.id)?.agents[0].conversationID == idle.claudeID)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func historyThatCarriesItsTurnResultsSkipsTheTurnLog(_ hasTurnResults: Bool) async throws {
        let own = TurnResult(isError: false, subtype: "success", text: "own", durationMs: 1, costUSD: nil)
        var provider = HistoryStubProvider()
        provider.history = .fixed(RebuiltHistory(
            records: [HistoryRecord(events: [.unrecognized(.string("record")), .turnCompleted(own)], timestamp: .distantPast)],
            info: nil, contextUsage: nil, hasTurnResults: hasTurnResults
        ))
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .zero, providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        // The live turn left its result in the agent's `TurnLog`, timed after the record.
        let idle = try await idleAgent(f)
        let log = TurnLog(directory: f.paths.projectDirectory(idle.session.projectID).appending(path: "turns", directoryHint: .isDirectory))
        #expect(await TerminalProbe.eventually { log.read(idle.agent).count == 1 })
        #expect(await f.agents.evictIdleConversations() == [idle.agent])

        let (snapshot, _) = try await f.agents.subscribe(idle.agent)
        let results = Self.turnResults(snapshot.conversation)
        #expect(results.first == own)
        #expect(results.count == (hasTurnResults ? 1 : 2))
    }
}
