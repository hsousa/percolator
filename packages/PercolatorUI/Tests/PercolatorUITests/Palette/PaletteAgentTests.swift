import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// The window session's agent rows in "This Session" (#1318).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteAgentRowsTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()
    let current = SessionID(host: F.localID, local: "s1")
    let agent = AgentID(host: F.localID, local: "a-s1")
    static let agentRows = ["Change Model…", "Change Effort…", "Change Permission Mode…", "Rename Agent…", "Compact Conversation", "Clear Conversation"]

    init() {
        source.projects[.local] = [F.project("p", name: "App")]
        source.sessions[.local] = [F.session("s1", name: "Fix login", project: "p")]
    }

    var plugin: CurrentSessionPalettePlugin { CurrentSessionPalettePlugin(source: source, actions: actions) }

    static func facts(
        _ agent: AgentID, settings: AgentSettings? = nil, provider: ProviderInfo? = nil, listsCommands: Bool = true,
        known: [String] = [], disabled: ComposerDisabledReason? = nil, isTurnActive: Bool = false
    ) -> PaletteAgent {
        var value = Agent(id: agent, conversationID: nil, previousConversationIDs: [])
        value.settings = settings
        let input = StatusBarModel.Input(
            agent: value, projectDefaults: nil, catalog: [], usage: nil, accountName: "", limitActive: false, provider: provider)
        return PaletteAgent(
            status: input, providerListsCommands: listsCommands, known: known, disabled: disabled, isTurnActive: isTurnActive)
    }

    func context(focused: AgentID?) -> PaletteContext {
        PaletteContext(windowHost: .local, hosts: F.hosts, session: current, agent: focused)
    }

    func titles(agent focused: AgentID? = nil) -> [String] {
        let context = context(focused: focused)
        return plugin.items(in: context).map(\.title).filter(Self.agentRows.contains)
    }

    func row(_ title: String) throws -> PaletteItem {
        try #require(plugin.items(in: F.context(session: current)).first { $0.title == title })
    }

    func page(_ title: String) throws -> PalettePage {
        try #require(try row(title).pushed("choose"))
    }

    @Test func theSessionsOnlyAgentGetsItsRows() {
        source.agents[agent] = Self.facts(agent)
        #expect(titles() == Self.agentRows)
    }

    @Test func noRowsWithoutTheAgentsFacts() {
        #expect(titles().isEmpty, "not connected")
    }

    /// #1454: the focused agent's name; a host without the page offers none.
    @Test func renameActsOnTheFocusedAgent() throws {
        source.agents[agent] = Self.facts(agent)
        guard case .pushPage(let make)? = try row("Rename Agent…").actions.first?.effect else { return #expect(Bool(false), "no page") }
        _ = make()
        #expect(actions.log == ["rename-agent \(agent) \(current) local"])
        actions.capabilities = .all.subtracting(.agents)
        #expect(!titles().contains("Rename Agent…"))
    }

    @Test func destructiveSessionRowsStayLast() {
        source.agents[agent] = Self.facts(agent)
        let all = plugin.items(in: F.context(session: current)).map(\.title)
        #expect(all.first == "New Terminal")
        #expect(all.last == "Archive Session")
    }

    @Test func withSeveralAgentsOnlyTheFocusedOneIsActedOn() throws {
        let second = AgentID(host: F.localID, local: "second")
        source.sessions[.local]?[0].agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: []))
        source.agents[agent] = Self.facts(agent)
        source.agents[second] = Self.facts(second)
        #expect(titles().isEmpty, "none focused: never guessed")
        #expect(titles(agent: second) == Self.agentRows)
        let context = context(focused: second)
        try #require(plugin.items(in: context).first { $0.title == "Compact Conversation" }).run("run")
        #expect(actions.log == ["agent mac:second local"])
    }

    @Test func aFocusedAgentOfAnotherSessionIsIgnored() {
        source.agents[agent] = Self.facts(agent)
        #expect(titles(agent: AgentID(host: F.localID, local: "elsewhere")) == Self.agentRows)
    }

    @Test func theModelStepChecksTheCurrentOneAndPicksOnlyTheModel() throws {
        source.agents[agent] = Self.facts(agent, settings: AgentSettings(model: "sonnet", effort: "high"))
        #expect(try row("Change Model…").subtitle == "Sonnet")
        let models = try page("Change Model…").items
        #expect(models.map(\.title) == ["Default", "Opus", "Sonnet", "Haiku", "Fable"])
        #expect(models.filter(\.isChecked).map(\.title) == ["Sonnet"])
        #expect(models.allSatisfy { $0.symbol == nil })
        try #require(models.first { $0.title == "Opus" }).run("set")
        #expect(actions.commands == [.pick(.model, "opus")])
    }

    @Test func theEffortAndModeStepsPickTheirOwnField() throws {
        source.agents[agent] = Self.facts(agent, settings: AgentSettings(effort: "high", permissionMode: "plan"))
        #expect(try page("Change Effort…").items.filter(\.isChecked).map(\.title) == ["High"])
        #expect(try page("Change Permission Mode…").items.filter(\.isChecked).map(\.title) == ["Plan"])
        try #require(try page("Change Effort…").items.first { $0.title == "Max" }).run("set")
        try #require(try page("Change Permission Mode…").items.first { $0.title == "Plan" }).run("set")
        #expect(actions.commands == [.pick(.effort, "max"), .pick(.permissionMode, "plan")])
    }

    @Test func aProviderWithoutEffortLevelsOrModesHasNoSuchRows() {
        let codex = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, slashCommands: false)
        source.agents[agent] = Self.facts(agent, provider: codex, listsCommands: false)
        let items = plugin.items(in: F.context(session: current)).map(\.title)
        #expect(!items.contains("Change Effort…"))
        #expect(!items.contains("Change Permission Mode…"))
        #expect(!items.contains("Change Model…"), "no catalog, no aliases")
        #expect(!items.contains("Compact Conversation"))
        #expect(items.contains("New Chat"))
    }

    @Test func aRunningTurnKeepsCompactAndDropsClear() {
        source.agents[agent] = Self.facts(agent, isTurnActive: true)
        #expect(titles().contains("Compact Conversation"))
        #expect(!titles().contains("Clear Conversation"))
    }

    @Test func anUnavailableProviderOffersNeitherCompactNorClear() {
        source.agents[agent] = Self.facts(agent, disabled: .providerUnavailable)
        #expect(titles() == Array(Self.agentRows.prefix(4)))
    }

    @Test func aCommandTheProviderDoesNotListIsNotOffered() {
        source.agents[agent] = Self.facts(agent, known: ["help"])
        #expect(titles() == Array(Self.agentRows.prefix(4)))
    }

    @Test func compactAndClearRunTheirCommands() throws {
        source.agents[agent] = Self.facts(agent)
        try row("Compact Conversation").run("run")
        try row("Clear Conversation").run("run")
        #expect(actions.commands == [.compact, .clear])
    }

    @Test(arguments: [
        ("opus", "Change Model…"), ("max", "Change Effort…"), ("plan", "Change Permission Mode…"), ("context", "Compact Conversation"),
    ])
    func typingAValueFindsItsRow(query: String, title: String) {
        source.agents[agent] = Self.facts(agent)
        let model = PaletteModel(plugins: [plugin], context: F.context(session: current))
        model.query = query
        #expect(model.selectedRow?.item.title == title)
    }

    @Test func typingInterruptFindsStopSession() {
        source.sessions[.local]?[0].agents[0].turn = .running
        let model = PaletteModel(plugins: [plugin], context: F.context(session: current))
        model.query = "interrupt"
        #expect(model.selectedRow?.item.title == "Stop Session")
    }
}

/// The facts read from a host's store, and what a row's command sends (#1318).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteAgentStoreTests {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let agent = AgentID(host: host, local: "a")
    nonisolated static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root,
        status: .idle, agents: [Agent(
            id: agent, conversationID: nil, previousConversationIDs: [], settings: AgentSettings(permissionMode: "plan"))],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))

    /// Records every request; prompts answer as told.
    final class RecordingLink: DaemonLink, Sendable {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
            snapshot: Snapshot(projects: [], sessions: [session], providers: [], modelCatalogs: [:], slashCommands: [:], slashCommandDetails: [:]),
            seq: 0)
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        let requests = Mutex<[Request]>([])
        let answer: Response

        init(answer: Response = .accepted) {
            self.answer = answer
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .agentPrompt, .agentClear, .agentSetSettings:
                requests.withLock { $0.append(request) }
                return answer
            default: return .accepted
            }
        }

        func close() async { continuation.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: RecordingLink
        func connect() async throws -> any DaemonLink { link }
    }

    func connected(_ link: RecordingLink) async -> DaemonStore {
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await HostFixtures.eventually { store.session(Self.session.id) != nil })
        return store
    }

    @Test func aStoreThatIsNotConnectedHasNoFacts() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        #expect(PaletteAgent(agentID: Self.agent, session: Self.session, store: store, liveCommands: []) == nil)
    }

    @Test func aConnectedStoreHasThemUnlessTheAgentIsGone() async throws {
        let store = await connected(RecordingLink())
        let facts = try #require(PaletteAgent(agentID: Self.agent, session: Self.session, store: store, liveCommands: ["compact"]))
        #expect(facts.context.compact?.enabled == true)
        #expect(facts.context.clear == nil, "the live list lacks it")
        let gone = AgentID(host: Self.host, local: "gone")
        #expect(PaletteAgent(agentID: gone, session: Self.session, store: store, liveCommands: []) == nil)
        await store.stop()
    }

    @Test func compactSendsTheSlashCommandAsAPrompt() async {
        let link = RecordingLink()
        let store = await connected(link)
        let state = AgentSurfaceState()
        await state.run(.compact, agent: Self.agent, store: store).value
        #expect(link.requests.withLock { $0 } == [.agentPrompt(AgentPromptParams(agentID: Self.agent, text: "/compact"))])
        #expect(state.toast.message == nil)
        await store.stop()
    }

    /// The pick is merged when it runs, never when the row was built: the mode set meanwhile stays.
    @Test func aPickKeepsTheSettingsTheAgentHasNow() async {
        let link = RecordingLink()
        let store = await connected(link)
        await AgentSurfaceState().run(.pick(.model, "opus"), agent: Self.agent, store: store).value
        let sent = SetAgentSettingsParams(agentID: Self.agent, settings: AgentSettings(model: "opus", permissionMode: "plan"))
        #expect(link.requests.withLock { $0 } == [.agentSetSettings(sent)])
        await store.stop()
    }

    @Test func aPickForAnAgentThatIsGoneSendsNothing() async {
        let link = RecordingLink()
        let store = await connected(link)
        await AgentSurfaceState().run(.pick(.model, "opus"), agent: AgentID(host: Self.host, local: "gone"), store: store).value
        #expect(link.requests.withLock { $0.isEmpty })
        await store.stop()
    }

    @Test(arguments: [PaletteAgentCommand.compact, .clear, .pick(.model, "opus")])
    func aRefusalShowsInTheSurfacesToast(command: PaletteAgentCommand) async {
        let link = RecordingLink(answer: .failure(ProtocolError(code: .invalidRequest, message: "turn running")))
        let store = await connected(link)
        let state = AgentSurfaceState()
        await state.run(command, agent: Self.agent, store: store).value
        #expect(link.requests.withLock { $0.count } == 1)
        #expect(state.toast.message?.contains("turn running") == true)
        await store.stop()
    }
}
