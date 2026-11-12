import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// What a `HistoryStubProvider` answers for a conversation's history.
private enum HistoryAnswer: Sendable {
    /// Claude's own answer (the transcript FakeClaude's fixture points at).
    case claude
    case fixed(RebuiltHistory?)
}

/// A mirror that publishes `finalEvent` from `stop()` only, after a pause: what a provider's last read looks like when it
/// takes a while (a process asked for the last items).
private actor StubMirror: HistoryMirror {
    let finalEvent: AgentEvent
    let publish: @Sendable (AgentEvent) -> Void
    private(set) var starts = 0
    private(set) var stops = 0
    private var stopped = false

    init(finalEvent: AgentEvent, publish: @escaping @Sendable (AgentEvent) -> Void) {
        self.finalEvent = finalEvent
        self.publish = publish
    }

    func start() { starts += 1 }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        stops += 1
        try? await Task.sleep(for: .milliseconds(200))
        publish(finalEvent)
    }
}

/// Holds each `makeMirror` call until `releaseAll()`, so a test can act while `startMirroring` is suspended in it.
private actor MirrorGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func pass() async {
        if released { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func waitUntilEntered(_ count: Int) async {
        while waiting.count < count { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
    }

    func releaseAll() {
        released = true
        let all = waiting
        waiting = []
        for continuation in all { continuation.resume() }
    }
}

/// The mirrors a `HistoryStubProvider` made, in order.
private final class StubMirrors: Sendable {
    private let made = Mutex<[StubMirror]>([])
    func add(_ mirror: StubMirror) { made.withLock { $0.append(mirror) } }
    var all: [StubMirror] { made.withLock { $0 } }
}

/// Claude for launching and resuming; its history (rebuild, mirror, created conversations) is the test's.
private struct HistoryStubProvider: AgentProvider {
    var history: HistoryAnswer = .claude
    /// nil: Claude's answer.
    var created: [String]?
    /// Published by each mirror's `stop()`, nil: Claude's own mirror.
    var finalEvent: AgentEvent?
    let mirrors = StubMirrors()
    /// Every `makeMirror` waits for it (a stub mirror only).
    var gate: MirrorGate?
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
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, workspace: workspace,
            accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        switch history {
        case .claude: await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
        case .fixed(let answer): answer
        }
    }

    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        guard let finalEvent else {
            return await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
        }
        await gate?.pass()
        let mirror = StubMirror(finalEvent: finalEvent, publish: publish)
        mirrors.add(mirror)
        return mirror
    }

    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        if let created { return created }
        return await claude.conversationsCreated(since: since, excluding: excluding, context: context)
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

/// The supervisor's side of the history seam (`AgentProvider.rebuildHistory`/`makeMirror`/`conversationsCreated`), with a
/// provider whose history is the test's.
@Suite(.timeLimit(.minutes(1))) struct HistorySeamTests {
    private static func turnResults(_ conversation: Conversation) -> [TurnResult] {
        conversation.items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorsStopMakesItsFinalReadBeforeReturning() async throws {
        var provider = HistoryStubProvider()
        provider.finalEvent = .unrecognized(.string("final-read"))
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let mirror = try #require(provider.mirrors.all.last)
        #expect(provider.mirrors.all.count == 1)
        #expect(await mirror.starts == 1)
        #expect(await f.agents.isMirroring(idle.agent))
        #expect(await !f.agents.conversation(of: idle.agent).items.contains(.unrecognized(.string("final-read"))))

        await f.agents.stopMirroring(idle.agent)
        // No waiting: what the last read found is in the conversation once the stop returns.
        #expect(await f.agents.conversation(of: idle.agent).items.contains(.unrecognized(.string("final-read"))))
        #expect(await mirror.stops == 1)
        #expect(await !f.agents.isMirroring(idle.agent))
    }

    private static func context(_ f: ManagerFixture, _ session: Session) async throws -> (Session, Project) {
        let stored = try #require(await f.store.session(session.id))
        let project = try #require(await f.store.project(stored.projectID))
        return (stored, project)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorMadeWhileStopMirroringRunsIsDroppedUnstartedAndUnstopped() async throws {
        var provider = HistoryStubProvider()
        provider.finalEvent = .unrecognized(.string("final-read"))
        let gate = MirrorGate()
        provider.gate = gate
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let (session, project) = try await Self.context(f, idle.session)

        let start = Task { await f.agents.startMirroring(idle.agent, in: session, project: project) }
        await gate.waitUntilEntered(1)
        await f.agents.stopMirroring(idle.agent)
        await gate.releaseAll()
        await start.value

        let mirror = try #require(provider.mirrors.all.first)
        #expect(provider.mirrors.all.count == 1)
        #expect(await mirror.starts == 0)
        #expect(await mirror.stops == 0)
        #expect(await !f.agents.isMirroring(idle.agent))
        #expect(await !f.agents.conversation(of: idle.agent).items.contains(.unrecognized(.string("final-read"))))
    }

    @Test(.timeLimit(.minutes(1)))
    func ofTwoOverlappingStartsOnlyTheSecondMirrorStarts() async throws {
        var provider = HistoryStubProvider()
        provider.finalEvent = .unrecognized(.string("final-read"))
        let gate = MirrorGate()
        provider.gate = gate
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let (session, project) = try await Self.context(f, idle.session)

        let first = Task { await f.agents.startMirroring(idle.agent, in: session, project: project) }
        await gate.waitUntilEntered(1)
        let second = Task { await f.agents.startMirroring(idle.agent, in: session, project: project) }
        await gate.waitUntilEntered(2)
        await gate.releaseAll()
        await first.value
        await second.value

        let made = provider.mirrors.all
        #expect(made.count == 2)
        var starts: [Int] = []
        var stops: [Int] = []
        for mirror in made {
            starts.append(await mirror.starts)
            stops.append(await mirror.stops)
        }
        #expect(starts.reduce(0, +) == 1)
        #expect(stops == [0, 0])
        #expect(await f.agents.isMirroring(idle.agent))
        await f.agents.stopMirroring(idle.agent)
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

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anAdoptionTakesOnlyAConversationTheProviderReports(_ reported: Bool) async throws {
        let newID = UUID().uuidString.lowercased()
        var provider = HistoryStubProvider()
        provider.created = reported ? [newID] : []
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        // A transcript Claude itself would adopt.
        try "{}\n".write(to: f.transcriptURL(for: newID), atomically: true, encoding: .utf8)

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].mode == .rendered)
        #expect(returned.agents[0].conversationID == (reported ? newID : idle.claudeID))
        #expect(returned.agents[0].previousConversationIDs == (reported ? [idle.claudeID] : []))
    }
}
