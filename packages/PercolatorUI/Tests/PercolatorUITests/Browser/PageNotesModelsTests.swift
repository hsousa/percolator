import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A daemon holding one note; a send is accepted or refused.
@MainActor @Observable private final class OneNoteSource: BrowserNotesSource {
    var sessions: [SessionID: Session] = [:]
    var linkGeneration = 0
    @ObservationIgnored var refusal: ProtocolError?
    static let note = PromptNote(id: "n", text: "Bigger", target: .element(PageElement(selector: ["#a"], tag: "a", x: 0, y: 0, width: 0.1, height: 0.1)))

    func session(_ id: SessionID) -> Session? { sessions[id] }
    func browserNotesEvents(for tab: BrowserTabID) -> AsyncStream<BrowserNotes> { AsyncStream { _ in } }
    func browserNotes(of tab: BrowserTabID) async throws -> BrowserNotes {
        BrowserNotes(sessionID: PageNotesModelsTests.key("b").session, tabID: tab, notes: [Self.note])
    }
    func lookUpPageElement(_ params: BrowserNoteLookupParams) async throws -> BrowserNoteFound { BrowserNoteFound(view: nil, element: nil) }
    func addBrowserNote(_ params: BrowserNoteAddParams) async throws -> PromptNote { Self.note }
    func editBrowserNote(_ params: BrowserNoteEditParams) async throws {}
    func removeBrowserNote(_ target: BrowserNoteTarget) async throws {}
    func setBrowserNotesAgent(_ params: BrowserNoteAgentParams) async throws {}
    func sendBrowserNotes(_ params: BrowserNoteSendParams) async throws { if let refusal { throw refusal } }
}

/// A window's page notes (#1646, #1647), shared by both apps: one mode per tab, and who the notes go to by default.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PageNotesModelsTests {
    static let host = HostID(rawValue: "h")
    static func agent(_ local: String) -> AgentID { AgentID(host: host, local: local) }
    static func key(_ tab: String) -> BrowserTabKey {
        BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: tab))
    }

    static func session(tabs: [String] = ["b"]) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        var session = Session(
            id: key("b").session, projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root, status: .idle,
            agents: ["a1", "a2"].map { Agent(id: agent($0), conversationID: nil, previousConversationIDs: []) },
            createdAt: created, lastActivityAt: created)
        session.browserTabs = tabs.map { BrowserTab(id: key($0).tab, url: "https://a.test/") }
        return session
    }

    private struct NoConnector: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw CancellationError() }
    }

    private let store = DaemonStore(connector: NoConnector())

    @Test func aTabKeepsItsModeUntilItIsGone() {
        let models = PageNotesModels()
        let a = models.model(for: Self.key("a"), store: store), b = models.model(for: Self.key("b"), store: store)
        #expect(a !== b && models.model(for: Self.key("a"), store: store) === a)
        a.message = "typed"
        models.retain(sessions: [Self.session(tabs: ["a"])])
        #expect(models.model(for: Self.key("a"), store: store) === a && a.message == "typed")
        #expect(models.model(for: Self.key("b"), store: store) !== b)
        models.removeAll()
        #expect(models.isEmpty)
    }

    /// Re-paired or on a new route: the same host and tab, another store.
    @Test func aReplacedStoreGetsItsOwnModelWithTheMessage() {
        let models = PageNotesModels(), other = DaemonStore(connector: NoConnector())
        let old = models.model(for: Self.key("a"), store: store)
        old.message = "typed"
        let new = models.model(for: Self.key("a"), store: other)
        #expect(new !== old && new.message == "typed")
        #expect(models.model(for: Self.key("a"), store: store) === old, "a view on its way out")
        #expect(models.model(for: Self.key("a"), store: other) === new)
    }

    /// Simulator tabs keep theirs beside the pages' (#1648).
    @Test func aSimulatorTabKeepsItsModeUntilItIsGone() {
        let models = PageNotesModels(), tab = SimulatorTabID(host: Self.host, local: "b")
        var session = Self.session()
        session.simulatorTabs = [SimulatorTab(id: tab, udid: "U")]
        let key = SimulatorTabKey(session: session.id, tab: tab)
        let model = models.model(for: key, store: store)
        #expect(model !== models.model(for: Self.key("b"), store: store))
        models.retain(sessions: [session])
        #expect(models.model(for: key, store: store) === model)
        session.simulatorTabs = []
        models.retain(sessions: [session])
        #expect(models.model(for: key, store: store) !== model)
    }

    @Test func theAgentLastShownOrFocusedGetsTheNotes() {
        let models = PageNotesModels(), session = Self.session(), id = session.id.description
        #expect(models.lastViewedAgent(in: session, selection: SurfaceSelection()) == nil)
        #expect(models.lastViewedAgent(in: session, selection: SurfaceSelection(main: .agent(Self.agent("a1")))) == Self.agent("a1"))

        var old = ClientSceneState(), new = ClientSceneState()
        new.selections[id] = SurfaceSelection(main: .agent(Self.agent("a2")))
        models.sceneChanged(from: old, to: new)
        old = new
        new.selections[id] = SurfaceSelection(main: .browser(Self.key("b").tab))
        new.focus[id] = .browser(Self.key("b").tab)
        models.sceneChanged(from: old, to: new)
        #expect(models.lastViewedAgent(in: session, selection: new.selections[id]!) == Self.agent("a2"), "the browser took its place")
        old = new
        new.focus[id] = .agent(Self.agent("a1"))
        models.sceneChanged(from: old, to: new)
        #expect(models.lastViewedAgent(in: session, selection: SurfaceSelection()) == Self.agent("a1"))
        models.removeAll()
        #expect(models.lastViewedAgent(in: session, selection: SurfaceSelection()) == nil, "another host")
    }

    @Test func anIOSWindowDropsTheNotesOfGoneTabsAndHosts() {
        let memory = SceneViewMemory()
        memory.show(host: .local)
        let model = memory.notes.model(for: Self.key("b"), store: store)
        memory.retain(sessions: [Self.session()])
        #expect(memory.notes.model(for: Self.key("b"), store: store) === model)
        memory.retain(sessions: [Self.session(tabs: [])])
        #expect(memory.notes.isEmpty)
        _ = memory.notes.model(for: Self.key("b"), store: store)
        memory.show(host: HostRef(rawValue: "remote:abc")!)
        #expect(memory.notes.isEmpty)
    }

    @Test func thePageTakesTheKeysWhenTheModeBeginsAndWhenAsked() {
        let follower = PageNotesFocusFollower()
        follower.start(at: 3)
        #expect(!follower.takes(3, entered: false))
        #expect(follower.takes(3, entered: true))
        #expect(follower.takes(4, entered: false))
        #expect(!follower.takes(4, entered: false))
    }

    /// The notice names the agent only among several; Show opens it, and both ways out drop the notice.
    @Test func theNoticeShowsTheAgentThatGotTheNotes() async throws {
        let source = OneNoteSource()
        source.sessions[Self.key("b").session] = Self.session()
        let model = TabNotesModel(key: Self.key("b"), source: source)
        model.setShown(true)
        model.activate()
        #expect(await waitUntil { !model.notes.isEmpty })
        #expect(PageNoteItem.items(of: model).map(\.title) == ["Bigger"])
        var shown: [AgentID] = []
        var alone = Self.session()
        alone.agents.removeLast()
        #expect(model.notice(in: alone, providers: [], show: { shown.append($0) }) == nil)

        source.refusal = ProtocolError(code: .invalidRequest, message: "No")
        model.send(lastViewed: Self.agent("a1"))
        #expect(await waitUntil { model.outcome != nil })
        let refused = model.notice(in: alone, providers: [], show: { shown.append($0) })
        let failed = try #require(refused)
        #expect(failed.notice.severity == .error)
        failed.dismiss?()
        #expect(model.outcome == nil && model.isActive)

        source.refusal = nil
        model.send(lastViewed: Self.agent("a1"))
        #expect(await waitUntil { model.outcome != nil })
        #expect(model.notice(in: alone, providers: [], show: { _ in })?.notice.title == "Notes sent to the agent.")
        let sent = model.notice(in: Self.session(), providers: [], show: { shown.append($0) })
        let named = try #require(sent)
        #expect(named.notice.title != "Notes sent to the agent.")
        named.perform(TabNotesModel.Outcome.show, nil)
        #expect(shown == [Self.agent("a1")] && model.outcome == nil)
    }
}
