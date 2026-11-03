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
        try await store.updateBrowserTab(BrowserUpdateParams(tabID: Self.browserTab, url: "http://localhost:5173/docs"))
        #expect(hub.lastSeq == seq + 1)
        let params = BrowserUpdateParams(tabID: Self.browserTab, url: "http://localhost:5173/docs", title: "Docs")
        let updated = try await store.updateBrowserTab(params)
        #expect(updated.browserTabs == [BrowserTab(id: Self.browserTab, url: "http://localhost:5173/docs", title: "Docs")])
        #expect(hub.lastSeq == seq + 2)
        try await store.updateBrowserTab(params)
        #expect(hub.lastSeq == seq + 2)
        // A stale title for another URL changes nothing either.
        try await store.updateBrowserTab(BrowserUpdateParams(tabID: Self.browserTab, url: "http://localhost:5173/", title: "Home"))
        #expect(hub.lastSeq == seq + 2)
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
        #expect(await browserCode { try await store.updateBrowserTab(BrowserUpdateParams(tabID: Self.browserTab, url: "https://example.com")) } == .notFound)
    }
}
