import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Live browser tab fields (#319): in memory and on the wire, never in the stored session.
@Suite(.timeLimit(.minutes(1))) struct BrowserLiveStateTests {
    static let host = HostID(rawValue: "t")

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let store: StateStore
        let session: Session
        let tab: BrowserTabID

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            let hub = EventHub()
            let store = StateStore(paths: paths, hub: hub)
            let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
            _ = try await store.addProject(at: project.path) { project }
            let session = Session(
                id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
                agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
            )
            try await store.insert(session)
            let tab = try await store.openBrowserTab(url: "https://a.test/", region: .side, in: session.id, newID: BrowserTabID(host: host, local: "b"))
            return Rig(temp: temp, paths: paths, hub: hub, store: store, session: session, tab: tab)
        }

        /// The session's stored payload text after pending writes land.
        func storedSession() async throws -> String {
            await store.flush()
            return try #require(try StateRows.sessionJSON(paths, session.id))
        }

        func tabNow() async -> BrowserTab? { await store.session(session.id)?.browserTabs?.first { $0.id == tab } }
    }

    @Test func setBrowserLivePublishesTheTabStateOnlyWhenItChanged() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        var events = rig.hub.subscribe().makeAsyncIterator()
        let state = await rig.store.setBrowserLive(rig.tab) { $0.loading = true; $0.contextID = 7 }
        #expect(state?.sessionID == rig.session.id)
        #expect(state?.tab.loading == true && state?.tab.contextID == 7)
        #expect(await rig.store.setBrowserLive(rig.tab) { $0.loading = true } == nil)
        let published = try #require(state)
        #expect(await events.next()?.event == .browserTabState(published))
        #expect(await rig.tabNow()?.contextID == 7)
        #expect(await rig.store.snapshot.sessions.first?.browserTabs?.first?.contextID == 7)
        #expect(await rig.store.session(containingBrowserTab: rig.tab)?.id == rig.session.id)
    }

    @Test func anUnknownTabIsIgnored() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        #expect(await rig.store.setBrowserLive(BrowserTabID(host: Self.host, local: "nope")) { $0.loading = true } == nil)
        #expect(await rig.store.session(containingBrowserTab: BrowserTabID(host: Self.host, local: "nope")) == nil)
    }

    /// Like `Session.git`: the row never holds live fields, before or after other saves, and a reload has none.
    @Test func liveFieldsAreNeverWrittenToTheSessionRow() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let before = try await rig.storedSession()
        await rig.store.setBrowserLive(rig.tab) {
            $0 = BrowserLiveState(loading: true, canGoBack: true, canGoForward: true, contextID: 7,
                                  viewport: BrowserViewport(w: 800, h: 600, scale: 2), agentActive: true)
        }
        #expect(try await rig.storedSession() == before, "a live change writes nothing")
        // A save of the session after the live change (a title arrives), and one through a layout op.
        try await rig.store.updateBrowserTab(BrowserTabs.Update(tabID: rig.tab, url: "https://a.test/", title: "A"))
        try await rig.store.updateSession(rig.session.id) { $0.name = "renamed" }
        let text = try await rig.storedSession()
        for key in ["loading", "canGoBack", "canGoForward", "contextID", "viewport", "agentActive"] {
            #expect(!text.contains("\"\(key)\""), "\(key) reached the stored session")
        }
        #expect(await rig.tabNow()?.title == "A")
        #expect(await rig.tabNow()?.contextID == 7, "an update keeps the live fields in memory")
        #expect(await rig.tabNow()?.agentActive == true)
        await rig.store.flush()
        let reloaded = StateStore(paths: rig.paths, hub: EventHub())
        try await reloaded.load()
        let tab = try #require(await reloaded.session(rig.session.id)?.browserTabs?.first)
        #expect(tab.title == "A" && tab.url == "https://a.test/")
        #expect(tab.live == BrowserLiveState.none)
    }

    /// A save of a sibling session in the same project rewrites this session's tabs: still stripped.
    @Test func aSiblingSaveStripsTheLiveFieldsToo() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        await rig.store.setBrowserLive(rig.tab) { $0.contextID = 7; $0.loading = true }
        let sibling = Session(
            id: SessionID(host: Self.host, local: "s2"), projectID: rig.session.projectID, name: "s2", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 2), lastActivityAt: Date(timeIntervalSince1970: 2)
        )
        try await rig.store.insert(sibling)
        let text = try await rig.storedSession()
        #expect(!text.contains("\"contextID\"") && !text.contains("\"loading\""))
        #expect(await rig.tabNow()?.contextID == 7)
    }

    @Test func closingTheTabDropsItsLiveStateWithIt() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        await rig.store.setBrowserLive(rig.tab) { $0.contextID = 7 }
        try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
        #expect(await rig.tabNow() == nil)
        #expect(await rig.store.setBrowserLive(rig.tab) { $0.contextID = 8 } == nil)
    }

    @Test func anArchivedSessionTakesOnlyAClear() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        await rig.store.setBrowserLive(rig.tab) { $0.contextID = 7 }
        try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
        #expect(await rig.store.setBrowserLive(rig.tab) { $0.loading = true } == nil)
        #expect(await rig.tabNow()?.contextID == 7)
        var events = rig.hub.subscribe().makeAsyncIterator()
        await rig.store.clearBrowserLive(in: rig.session.id)
        #expect(await rig.tabNow()?.live == BrowserLiveState.none)
        guard case .browserTabState(let cleared) = await events.next()?.event else {
            Issue.record("expected browser.tabState for the clear"); return
        }
        #expect(cleared.tab.live == BrowserLiveState.none && cleared.tab.url == "https://a.test/")
    }

    /// One `browser.tabState` per tab that had live state; a tab without any publishes nothing.
    @Test func clearPublishesOncePerChangedTab() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let second = try await rig.store.openBrowserTab(
            url: "https://b.test/", region: .side, in: rig.session.id, newID: BrowserTabID(host: Self.host, local: "b2")
        )
        let third = try await rig.store.openBrowserTab(
            url: "https://c.test/", region: .side, in: rig.session.id, newID: BrowserTabID(host: Self.host, local: "b3")
        )
        await rig.store.setBrowserLive(rig.tab) { $0.contextID = 7 }
        await rig.store.setBrowserLive(third) { $0.loading = true }
        var events = rig.hub.subscribe().makeAsyncIterator()
        await rig.store.clearBrowserLive(in: rig.session.id)
        await rig.store.clearBrowserLive(in: rig.session.id)
        // A marker event after the clears: anything published by them comes before it.
        await rig.store.setBrowserLive(second) { $0.agentActive = true }
        var cleared: [BrowserTabID] = []
        while let event = await events.next()?.event {
            guard case .browserTabState(let state) = event else { continue }
            if state.tab.id == second { break }
            #expect(state.tab.live == BrowserLiveState.none)
            cleared.append(state.tab.id)
        }
        #expect(Set(cleared) == [rig.tab, third] && cleared.count == 2)
        #expect(await rig.store.session(rig.session.id)?.browserTabs?.allSatisfy { $0.id == second || $0.live == .none } == true)
    }

    @Test func clearOfAnUnknownSessionDoesNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        await rig.store.clearBrowserLive(in: SessionID(host: Self.host, local: "nope"))
        #expect(await rig.tabNow()?.live == BrowserLiveState.none)
    }

    @Test func withoutContextStripsOnlyTheContextID() {
        var session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "s", workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", loading: true, contextID: 3)]
        #expect(session.withoutBrowserContext.browserTabs == [BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", loading: true)])
        let full = BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "u", title: "t", loading: true, canGoBack: true,
                              canGoForward: false, contextID: 3, viewport: BrowserViewport(w: 1, h: 2, scale: 2), agentActive: true)
        #expect(full.withoutLive == BrowserTab(id: full.id, url: "u", title: "t"))
    }

    /// #416: the inspector is live (never saved) and its context id is local-only like the page's.
    @Test func theInspectorIsLiveAndItsContextIsStripped() {
        let id = BrowserTabID(host: Self.host, local: "b")
        let open = BrowserTab(id: id, url: "u", inspector: BrowserInspector(contextID: 4))
        #expect(open.withoutLive == BrowserTab(id: id, url: "u"))
        #expect(open.withoutContext == BrowserTab(id: id, url: "u", inspector: BrowserInspector()))
        var session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "s", workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        session.browserTabs = [open]
        #expect(session.withoutBrowserContext.browserTabs == [BrowserTab(id: id, url: "u", inspector: BrowserInspector())])
        let event = DaemonServer.withoutBrowserContext(.browserTabState(BrowserTabState(sessionID: session.id, tab: open)))
        #expect(event == .browserTabState(BrowserTabState(sessionID: session.id, tab: BrowserTab(id: id, url: "u", inspector: BrowserInspector()))))
    }
}
