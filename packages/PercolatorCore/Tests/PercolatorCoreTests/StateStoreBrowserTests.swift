import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

extension StateStoreTests {
    static let browserTab = BrowserTabID(host: host, local: "b")

    private func browserCode(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func openingABrowserTabPersistsAndPublishesOnce() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let seq = hub.lastSeq
        let id = try await store.openBrowserTab(url: "http://localhost:5173/", region: .side, in: session.id, newID: Self.browserTab)
        #expect(id == Self.browserTab)
        #expect(hub.lastSeq == seq + 1)
        await store.flush()
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id))
        #expect(stored.browserTabs == [BrowserTab(id: Self.browserTab, url: "http://localhost:5173/")])
        #expect(stored.layout?.side == [.browser(Self.browserTab)])
        #expect(stored.layout?.sideCollapsed == false)
    }

    @Test func updatingABrowserTabPublishesAndAnUnchangedUpdatePublishesNothing() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        _ = try await store.openBrowserTab(url: "", region: .side, in: session.id, newID: Self.browserTab)
        let seq = hub.lastSeq
        try await store.updateBrowserTab(BrowserTabs.Update(tabID: Self.browserTab, url: "http://localhost:5173/docs"))
        #expect(hub.lastSeq == seq + 1)
        let params = BrowserTabs.Update(tabID: Self.browserTab, url: "http://localhost:5173/docs", title: "Docs")
        let updated = try await store.updateBrowserTab(params)
        #expect(updated.browserTabs == [BrowserTab(id: Self.browserTab, url: "http://localhost:5173/docs", title: "Docs")])
        #expect(hub.lastSeq == seq + 2)
        try await store.updateBrowserTab(params)
        #expect(hub.lastSeq == seq + 2)
        // A stale title for another URL changes nothing either.
        try await store.updateBrowserTab(BrowserTabs.Update(tabID: Self.browserTab, url: "http://localhost:5173/", title: "Home"))
        #expect(hub.lastSeq == seq + 2)
    }

    @Test func theAppearanceIsStoredWithOneUpsertAndSurvivesAReload() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        _ = try await store.openBrowserTab(url: "", region: .side, in: session.id, newID: Self.browserTab)
        let seq = hub.lastSeq
        let updated = try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .dark))
        #expect(updated.browserTabs?.first?.appearance == .dark)
        #expect(hub.lastSeq == seq + 1)
        await store.flush()
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.browserTabs?.first?.appearance == .dark)
    }

    @Test func theSameAppearanceAgainPublishesNothingAndNilClears() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        _ = try await store.openBrowserTab(url: "", region: .side, in: session.id, newID: Self.browserTab)
        try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .light))
        let seq = hub.lastSeq
        try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .light))
        #expect(hub.lastSeq == seq)
        let cleared = try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: nil))
        #expect(cleared.browserTabs?.first?.appearance == nil)
        #expect(hub.lastSeq == seq + 1)
        try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: nil))
        #expect(hub.lastSeq == seq + 1)
    }

    @Test func theAppearanceOfAnUnknownTabOrAnArchivedSessionIsRefused() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let seq = hub.lastSeq
        #expect(await browserCode { try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .dark)) } == .notFound)
        #expect(hub.lastSeq == seq)
        _ = try await store.openBrowserTab(url: "", region: .side, in: session.id, newID: Self.browserTab)
        try await store.updateSession(session.id) { $0.status = .archived }
        #expect(await browserCode { try await store.setBrowserAppearance(BrowserSetAppearanceParams(tabID: Self.browserTab, appearance: .dark)) } == .invalidRequest)
    }

    @Test func theFaviconIsStoredWithOneUpsertSurvivesAReloadAndRepeatsPublishNothing() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        _ = try await store.openBrowserTab(url: "https://example.com/", region: .side, in: session.id, newID: Self.browserTab)
        let seq = hub.lastSeq
        let png = BrowserTabsTests.png
        let updated = try await store.setBrowserFavicon(png, pageURL: "https://example.com/", of: Self.browserTab)
        #expect(updated.browserTabs?.first?.favicon == png)
        #expect(hub.lastSeq == seq + 1)
        try await store.setBrowserFavicon(png, pageURL: "https://example.com/", of: Self.browserTab)
        try await store.setBrowserFavicon(BrowserTabsTests.otherPNG, pageURL: "https://other.example/", of: Self.browserTab)
        #expect(hub.lastSeq == seq + 1)
        await store.flush()
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.browserTabs?.first?.favicon == png)
        let unknown = BrowserTabID(host: Self.host, local: "nope")
        #expect(await browserCode { try await store.setBrowserFavicon(png, pageURL: "https://example.com/", of: unknown) } == .notFound)
        // Archived: refused like every tab write.
        try await store.updateSession(session.id) { $0.status = .archived }
        #expect(await browserCode { try await store.setBrowserFavicon(nil, pageURL: "https://example.com/", of: Self.browserTab) } == .invalidRequest)
    }

    @Test func theLiveFieldStripKeepsTheAppearance() {
        let tab = BrowserTab(id: Self.browserTab, url: "u", loading: true, contextID: 3, appearance: .dark, favicon: BrowserTabsTests.png)
        #expect(tab.withoutLive.favicon == BrowserTabsTests.png)
        #expect(tab.withoutLive.appearance == .dark)
        #expect(tab.withoutLive.contextID == nil)
    }

    @Test func closingABrowserTabRemovesItInTheSameWrite() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        _ = try await store.openBrowserTab(url: "", region: .side, in: session.id, newID: Self.browserTab)
        let seq = hub.lastSeq
        let closed = try await store.applyLayout(.closeTab(.browser(Self.browserTab)), to: session.id)
        #expect(closed.browserTabs == nil)
        #expect(closed.layout?.side == [])
        #expect(hub.lastSeq == seq + 1)
    }

    @Test func browserTabsRefuseArchivedAndUnknownSessionsAndTabs() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        var archived = makeSession("a", project: project.id, at: 1)
        archived.status = .archived
        try await store.insert(archived)
        #expect(await browserCode { _ = try await store.openBrowserTab(url: "", region: .side, in: archived.id, newID: Self.browserTab) } == .invalidRequest)
        let missing = SessionID(host: Self.host, local: "nope")
        #expect(await browserCode { _ = try await store.openBrowserTab(url: "", region: .side, in: missing, newID: Self.browserTab) } == .notFound)
        #expect(await browserCode { try await store.updateBrowserTab(BrowserTabs.Update(tabID: Self.browserTab, url: "https://example.com")) } == .notFound)
    }
}
