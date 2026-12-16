import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #728: the store tells its daemon which sessions this app shows (`session.visible`), after each connect and on change.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreVisibilityTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)
    static let other = Fixtures.session("other", in: project, created: 1)

    static func welcome() -> Welcome { Fixtures.welcome(projects: [project], sessions: [main, other]) }

    private func sent(_ link: ScriptedLink) -> [[SessionID]] {
        link.requests.compactMap { if case .sessionVisible(let params) = $0 { params.sessionIDs } else { nil } }
    }

    private func connected(_ link: ScriptedLink, connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate(),
                           visible: Set<SessionID> = []) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.setVisibleSessions(visible)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.visibilitySettled()
        return store
    }

    @Test func theSetGoesOutAfterWelcomeAndOnlyChangesFollow() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link, visible: [Self.main.id])
        #expect(sent(link) == [[Self.main.id]])
        #expect(store.visibleSessions == [Self.main.id])
        store.setVisibleSessions([Self.main.id]) // unchanged: nothing sent
        store.setVisibleSessions([Self.main.id, Self.other.id])
        await store.visibilitySettled()
        #expect(sent(link) == [[Self.main.id], [Self.main.id, Self.other.id].sorted { $0.description < $1.description }])
        store.setVisibleSessions([])
        await store.visibilitySettled()
        #expect(sent(link).last == [])
        await store.stop()
    }

    @Test func shownPanelTabsGoOutWithTheSessionsAndOnlyChangesFollow() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        let tab = PanelTabID(host: Self.main.id.host, local: "p")
        store.setVisiblePanelTabs([tab])
        await store.visibilitySettled()
        let params = link.requests.compactMap { if case .sessionVisible(let params) = $0 { params } else { nil } }
        #expect(params == [SessionVisibleParams(sessionIDs: [], panelTabIDs: [tab])])
        #expect(store.visiblePanelTabs == [tab])
        store.setVisiblePanelTabs([tab]) // unchanged: nothing sent
        store.setVisibleSessions([Self.main.id])
        store.setVisiblePanelTabs([])
        await store.visibilitySettled()
        let last = link.requests.compactMap { if case .sessionVisible(let params) = $0 { params } else { nil } }.last
        #expect(last == SessionVisibleParams(sessionIDs: [Self.main.id]))
        await store.stop()
    }

    /// No report means nothing shown: a fresh link with nothing shown sends nothing.
    @Test func nothingShownSendsNothingOnAFreshLink() async {
        let link = ScriptedLink(welcome: Self.welcome())
        let store = await connected(link)
        #expect(sent(link).isEmpty)
        await store.stop()
    }

    @Test func theNewestSetIsSentAgainAfterAReconnect() async {
        let first = ScriptedLink(welcome: Self.welcome())
        let second = ScriptedLink(welcome: Self.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, visible: [Self.main.id])
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        store.setVisibleSessions([Self.other.id]) // while disconnected: kept for the next link
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.visibilitySettled()
        #expect(sent(second) == [[Self.other.id]])
        await store.stop()
    }

    @Test func aRefusalIsNotRetriedUntilTheSetChanges() async {
        let link = ScriptedLink(welcome: Self.welcome()) { request in
            if case .sessionVisible = request { return .failure(ProtocolError(code: .invalidRequest, message: "unknown method")) }
            return .accepted
        }
        let store = await connected(link, visible: [Self.main.id])
        store.setVisibleSessions([Self.main.id])
        await store.visibilitySettled()
        #expect(sent(link).count == 1)
        store.setVisibleSessions([Self.other.id])
        await store.visibilitySettled()
        #expect(sent(link).count == 2)
        await store.stop()
    }
}
