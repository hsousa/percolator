import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `browser.tabState` (#319) replaces one tab of the mirrored session; unknown sessions/tabs are ignored.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserStateTests {
    private func connected(_ welcome: Welcome) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: { _ in .accepted })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventReplacesTheTabInTheMirror() async throws {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let other = BrowserTabID(host: Fixtures.host, local: "c")
        session.browserTabs = [BrowserTab(id: other, url: "https://other.test/"), BrowserTab(id: tab, url: "https://a.test/")]
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        let live = BrowserTab(id: tab, url: "https://a.test/", loading: true, canGoBack: false, contextID: 9, agentActive: true)
        link.emit(1, .browserTabState(BrowserTabState(sessionID: session.id, tab: live)))
        await waitUntil { store.session(session.id)?.browserTabs?.last?.loading == true }
        #expect(store.session(session.id)?.browserTabs == [BrowserTab(id: other, url: "https://other.test/"), live])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownSessionOrTabChangesNothing() async throws {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        session.browserTabs = [BrowserTab(id: tab, url: "https://a.test/")]
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        link.emit(1, .browserTabState(BrowserTabState(sessionID: SessionID(host: Fixtures.host, local: "x"), tab: BrowserTab(id: tab, url: "u"))))
        link.emit(2, .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "z"), url: "u"))))
        // A later upsert proves both events were consumed.
        var renamed = session
        renamed.name = "renamed"
        link.emit(3, .sessionUpserted(renamed))
        await waitUntil { store.session(session.id)?.name == "renamed" }
        #expect(store.session(session.id)?.browserTabs == session.browserTabs)
        await store.stop()
    }

    /// A tab's topic session comes from the mirror: the session holding it among several (not the first one), nil once
    /// that session is gone (its project removed) or for a tab no session holds.
    @Test(.timeLimit(.minutes(1)))
    func aTabsSessionIsTheMirroredOneHoldingIt() async throws {
        let first = Fixtures.project("one"), second = Fixtures.project("two")
        var plain = Fixtures.session("plain", in: first)
        plain.browserTabs = [BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "x"), url: "https://x.test/")]
        var holder = Fixtures.session("holder", in: first)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        holder.browserTabs = [BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "y"), url: "https://y.test/"),
                              BrowserTab(id: tab, url: "https://a.test/")]
        var removed = Fixtures.session("removed", in: second)
        let gone = BrowserTabID(host: Fixtures.host, local: "g")
        removed.browserTabs = [BrowserTab(id: gone, url: "https://g.test/")]
        let (store, link) = await connected(Fixtures.welcome(projects: [first, second], sessions: [plain, holder, removed]))
        #expect(store.browserSession(of: tab) == holder.id)
        #expect(store.browserSession(of: gone) == removed.id)
        #expect(store.browserSession(of: BrowserTabID(host: Fixtures.host, local: "nope")) == nil)
        link.emit(1, .projectRemoved(ProjectRemoved(projectID: second.id)))
        await waitUntil { store.session(removed.id) == nil }
        #expect(store.browserSession(of: gone) == nil)
        #expect(store.browserSession(of: tab) == holder.id)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionWithoutTabsIsLeftAlone() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        link.emit(1, .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: tab, url: "u"))))
        var renamed = session
        renamed.name = "renamed"
        link.emit(2, .sessionUpserted(renamed))
        await waitUntil { store.session(session.id)?.name == "renamed" }
        #expect(store.session(session.id)?.browserTabs == nil)
        await store.stop()
    }
}
