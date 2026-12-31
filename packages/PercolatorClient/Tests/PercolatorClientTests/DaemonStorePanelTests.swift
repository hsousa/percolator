import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1416 (ADR 0050): `DaemonStore`'s panel requests (topic held around each on a remote store) and `panelViews()`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePanelTests {
    nonisolated static let tab = PanelTab(id: PanelTabID(host: Fixtures.host, local: "pn"), panel: "prs")

    private func store(_ link: ScriptedLink, joinsTopics: Bool) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func everyPanelRequestHoldsTheSessionsTopicAndReadsItsAnswer() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let view = PanelView(sessionID: session.id, tabID: Self.tab.id, running: true)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            switch request {
            case .panelOpen: .panelTab(Self.tab)
            case .panelView: .panelView(view)
            case .panelAct: .panelActed(PanelActed(effect: .copy("x")))
            case .panelImage: .panelImage(PanelImage(state: .loaded, data: Data([1])))
            default: .accepted
            }
        })
        let store = await store(link, joinsTopics: true)
        #expect(try await store.openPanel(session: session.id, panel: "prs", props: ["a": .bool(true)], region: .side) == Self.tab)
        #expect(try await store.panelView(session: session.id, tab: Self.tab.id) == view)
        try await store.setPanelState(session: session.id, tab: Self.tab.id, state: ["q": .string("x")])
        let columns = PanelTableColumns(widths: ["a": 90])
        try await store.setPanelColumns(session: session.id, tab: Self.tab.id, table: "t", columns: columns)
        let input = PanelUserInput.detail(row: "r")
        #expect(try await store.actInPanel(session: session.id, tab: Self.tab.id, input: input, key: "panel-row-r") == PanelActed(effect: .copy("x")))
        try await store.trustPanel(session: session.id, panel: "prs", hash: "h")
        try await store.refreshPanel(session: session.id, tab: Self.tab.id)
        let url = "https://img.example.com/a.png"
        #expect(try await store.panelImage(session: session.id, tab: Self.tab.id, url: url).data == Data([1]))
        try await store.setPanelImageHost(session: session.id, tab: Self.tab.id, host: "img.example.com", allowed: true)
        try await store.setPanelImageHost(panel: "prs", project: project.id, host: "img.example.com", allowed: false)
        let sub = Request.sub(.session(session.id))
        let unsub = Request.unsub(.session(session.id))
        #expect(link.intents == [
            sub, .panelOpen(PanelOpenParams(sessionID: session.id, panel: "prs", props: ["a": .bool(true)], region: .side)), unsub,
            sub, .panelView(PanelTabTarget(sessionID: session.id, tabID: Self.tab.id)), unsub,
            sub, .panelSetState(PanelSetStateParams(sessionID: session.id, tabID: Self.tab.id, state: ["q": .string("x")])), unsub,
            sub, .panelSetColumns(PanelSetColumnsParams(sessionID: session.id, tabID: Self.tab.id, table: "t", columns: columns)), unsub,
            sub, .panelAct(PanelActParams(sessionID: session.id, tabID: Self.tab.id, input: input, key: "panel-row-r")), unsub,
            sub, .panelTrust(PanelTrustParams(sessionID: session.id, panel: "prs", hash: "h")), unsub,
            sub, .panelRefresh(PanelTabTarget(sessionID: session.id, tabID: Self.tab.id)), unsub,
            sub, .panelImage(PanelImageParams(sessionID: session.id, tabID: Self.tab.id, url: url)), unsub,
            sub, .panelSetImageHost(PanelImageHostParams(sessionID: session.id, tabID: Self.tab.id, host: "img.example.com", allowed: true)), unsub,
            .panelSetImageHost(PanelImageHostParams(panel: "prs", projectID: project.id, host: "img.example.com", allowed: false)),
        ])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func refusalsAndWrongAnswersThrowAndReleaseTheTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let refusal = ProtocolError(code: .panelNotFound, message: "No panel prs")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            switch request {
            case .panelOpen, .panelAct, .panelTrust, .panelRefresh, .panelImage, .panelSetImageHost: .failure(refusal)
            case .panelView: .panelTab(Self.tab)
            default: .panelTab(Self.tab)
            }
        })
        let store = await store(link, joinsTopics: true)
        await #expect(throws: refusal) { _ = try await store.openPanel(session: session.id, panel: "prs") }
        await #expect(throws: refusal) { try await store.actInPanel(session: session.id, tab: Self.tab.id, input: .detail(row: "r")) }
        await #expect(throws: refusal) { try await store.trustPanel(session: session.id, panel: "prs", hash: "h") }
        await #expect(throws: refusal) { try await store.refreshPanel(session: session.id, tab: Self.tab.id) }
        await #expect(throws: refusal) { _ = try await store.panelImage(session: session.id, tab: Self.tab.id, url: "https://x.example") }
        await #expect(throws: refusal) { try await store.setPanelImageHost(session: session.id, tab: Self.tab.id, host: "x.example", allowed: true) }
        await #expect(throws: refusal) { try await store.setPanelImageHost(panel: "prs", project: nil, host: "x.example", allowed: false) }
        await #expect(throws: ClientError.unexpectedResponse) { _ = try await store.panelView(session: session.id, tab: Self.tab.id) }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.setPanelState(session: session.id, tab: Self.tab.id, state: [:]) }
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func listingPanelsHoldsTheTopicAndThrowsRefusalsAndWrongAnswers() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let other = Fixtures.session("other", in: project)
        let info = PanelInfo(name: "prs", source: .host, folder: "/p", props: ["n": .number(1)])
        let refusal = ProtocolError(code: .notFound, message: "No session")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session, other]), responder: { request in
            guard case .panelList(let params) = request else { return .accepted }
            return params.sessionID == session.id ? .panels([info]) : .failure(refusal)
        })
        let store = await store(link, joinsTopics: true)
        #expect(try await store.listPanels(session: session.id) == [info])
        await #expect(throws: refusal) { _ = try await store.listPanels(session: other.id) }
        #expect(link.intents.contains(.panelList(PanelListParams(sessionID: session.id))))
        #expect(link.intents.first == .sub(.session(session.id)))
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func listingPanelsThrowsOnAWrongAnswer() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { _ in .accepted })
        let store = await store(link, joinsTopics: false)
        await #expect(throws: ClientError.unexpectedResponse) { _ = try await store.listPanels(session: session.id) }
        await store.stop()
    }

    @Test func viewEventsReachEveryStreamAndAreNotMirrored() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { _ in .accepted })
        let store = await store(link, joinsTopics: false)
        let sessionsBefore = store.sessions
        var first = store.panelViews().makeAsyncIterator()
        var second = store.panelViews().makeAsyncIterator()
        #expect(store.panelViewStreamCount == 2)
        let view = PanelView(sessionID: session.id, tabID: Self.tab.id, running: true)
        link.emit(1, .panelView(view))
        #expect(await first.next() == view)
        #expect(await second.next() == view)
        #expect(store.sessions == sessionsBefore)

        let task = Task { for await _ in store.panelViews() {} }
        #expect(await waitFor { store.panelViewStreamCount == 3 })
        task.cancel()
        await task.value
        #expect(await waitFor { store.panelViewStreamCount == 2 })
        await store.stop()
    }

    /// #1419: one model per panel tab over the store, shared by every view on it.
    @Test func theRegistrySharesOneModelPerTab() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: { _ in .accepted })
        let store = await store(link, joinsTopics: false)
        let registry = PanelTabModelRegistry(store: store)
        let key = PanelTabKey(session: SessionID(host: Fixtures.host, local: "s"), tab: Self.tab.id)
        let first = registry.acquire(key)
        #expect(registry.acquire(key) === first && first.key == key)
        registry.release(key)
        registry.release(key)
        registry.stopWarm()
        await store.stop()
    }
}
