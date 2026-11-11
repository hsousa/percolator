import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `browser.viewer` (#323) reaches every stream of its tab, and only those; ended streams are dropped.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserViewerTests {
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
    func viewerEventsReachTheirTabsStreamsOnly() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let other = BrowserTabID(host: Fixtures.host, local: "c")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        var first = store.browserViewerEvents(for: tab).makeAsyncIterator()
        var second = store.browserViewerEvents(for: tab).makeAsyncIterator()
        var elsewhere = store.browserViewerEvents(for: other).makeAsyncIterator()
        #expect(store.browserViewerStreamCount == 3)
        link.emit(1, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: BrowserTabID(host: Fixtures.host, local: "ghost"), kind: .cursor(9))))
        link.emit(2, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(2))))
        link.emit(3, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: other, kind: .cursor(3))))
        #expect(await first.next() == .cursor(2))
        #expect(await second.next() == .cursor(2))
        #expect(await elsewhere.next() == .cursor(3))
        await store.stop()
    }

    /// #417: the inspector's cursor/caret/keys reach the inspector's streams only; an untagged event is the page's.
    @Test(.timeLimit(.minutes(1)))
    func viewerEventsReachTheirSurfacesStreamsOnly() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        var page = store.browserViewerEvents(for: tab).makeAsyncIterator()
        var inspector = store.browserViewerEvents(for: tab, surface: .inspector).makeAsyncIterator()
        link.emit(1, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(7), surface: .inspector)))
        link.emit(2, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(2))))
        link.emit(3, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(3), surface: .page)))
        link.emit(4, .browserViewer(BrowserViewerEvent(sessionID: session.id, tabID: tab, kind: .cursor(8), surface: .inspector)))
        #expect(await page.next() == .cursor(2))
        #expect(await page.next() == .cursor(3))
        #expect(await inspector.next() == .cursor(7))
        #expect(await inspector.next() == .cursor(8))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEndedStreamIsDropped() async throws {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [Fixtures.session("main", in: project)]))
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let task = Task { for await _ in store.browserViewerEvents(for: tab) {} }
        #expect(await poll { store.browserViewerStreamCount == 1 })
        task.cancel()
        await task.value
        #expect(await poll { store.browserViewerStreamCount == 0 })
        await store.stop()
    }

    /// Bounded poll: the stream table is not observed.
    private func poll(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
        }
        return condition()
    }
}
