import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `PreviewTabs` (#475, ADR 0004): pure rules for a session's file preview tabs.
@Suite(.timeLimit(.minutes(1))) struct PreviewTabsTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let first = PreviewTabID(host: host, local: "p1")
    static let fresh = PreviewTabID(host: host, local: "p2")

    static func session(tabs: [PreviewTab]? = nil, layout: SessionLayout? = nil) -> Session {
        Session(id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
                status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), layout: layout, previewTabs: tabs)
    }

    private func code(_ body: () throws -> Void) -> ProtocolError.Code? {
        do { try body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func openingAddsATabAtTheEndOfTheRegionAndShowsACollapsedOne() throws {
        var layout = Self.session().effectiveLayout
        layout.sideCollapsed = true
        let (session, tab) = try PreviewTabs.open(path: "a.md", region: .side, in: Self.session(layout: layout), newID: Self.fresh, isHome: false)
        #expect(tab == PreviewTab(id: Self.fresh, path: "a.md"))
        #expect(session.previewTabs == [tab])
        #expect(session.layout?.side.last == .preview(Self.fresh))
        #expect(session.layout?.sideCollapsed == false)
    }

    @Test func openingAFileAlreadyOpenRevealsItsTabInsteadOfASecond() throws {
        var layout = Self.session().effectiveLayout
        layout.side.append(.preview(Self.first))
        layout.sideCollapsed = true
        let tabs = [PreviewTab(id: Self.first, path: "a.md")]
        let (session, tab) = try PreviewTabs.open(path: "a.md", region: .main, in: Self.session(tabs: tabs, layout: layout), newID: Self.fresh, isHome: false)
        #expect(tab.id == Self.first)
        #expect(session.previewTabs == tabs)
        // Stays where it is (side), shown.
        #expect(session.layout?.region(of: .preview(Self.first)) == .side)
        #expect(session.layout?.sideCollapsed == false)
        #expect(session.layout?.main.contains(.preview(Self.first)) == false)
    }

    /// #666: a new preview tab joins the region where the session's preview tabs are.
    @Test func aNewTabJoinsItsSiblingsAndDefaultsToSide() throws {
        let layout = SessionLayout(main: [.agent(Self.agent), .preview(Self.first)])
        let before = Self.session(tabs: [PreviewTab(id: Self.first, path: "a.md")], layout: layout)
        let (joined, _) = try PreviewTabs.open(path: "b.md", region: nil, in: before, newID: Self.fresh, isHome: false)
        #expect(joined.layout?.main == [.agent(Self.agent), .preview(Self.first), .preview(Self.fresh)])
        let (alone, _) = try PreviewTabs.open(path: "b.md", region: nil, in: Self.session(), newID: Self.fresh, isHome: false)
        #expect(alone.layout?.side == [.preview(Self.fresh)])
    }

    @Test func anOpenTabTheLayoutLostIsPlacedAgain() throws {
        let tabs = [PreviewTab(id: Self.first, path: "/tmp/a.pdf")]
        let (session, tab) = try PreviewTabs.open(path: "/tmp/a.pdf", region: .main, in: Self.session(tabs: tabs), newID: Self.fresh, isHome: false)
        #expect(tab.id == Self.first)
        #expect(session.layout?.main.last == .preview(Self.first))
    }

    @Test func reopeningAnOpenShownTabChangesNothing() throws {
        var layout = Self.session().effectiveLayout
        layout.side.append(.preview(Self.first))
        layout.sideCollapsed = false
        let current = Self.session(tabs: [PreviewTab(id: Self.first, path: "a.md")], layout: layout)
        #expect(try PreviewTabs.open(path: "a.md", region: .side, in: current, newID: Self.fresh, isHome: false).session == current)
    }

    @Test func theCapHoldsButReopeningAnOpenFileStillWorks() throws {
        var session = Self.session()
        for n in 0..<PreviewTabs.maxTabs {
            session = try PreviewTabs.open(path: "f\(n).md", region: .side, in: session, newID: PreviewTabID(host: Self.host, local: "t\(n)"), isHome: false).session
        }
        #expect(session.previewTabs?.count == PreviewTabs.maxTabs)
        #expect(code { _ = try PreviewTabs.open(path: "more.md", region: .side, in: session, newID: Self.fresh, isHome: false) } == .invalidRequest)
        #expect(try PreviewTabs.open(path: "f0.md", region: .side, in: session, newID: Self.fresh, isHome: false).tab.local == "t0")
    }

    @Test func closingATabsSurfaceRemovesItUnlessTheBatchShowsItAgain() {
        var layout = Self.session().effectiveLayout
        let tabs = [PreviewTab(id: Self.first, path: "a.md"), PreviewTab(id: Self.fresh, path: "b.md")]
        let session = Self.session(tabs: tabs, layout: layout)
        layout.side = [.preview(Self.fresh)]
        #expect(PreviewTabs.removingClosed(by: [.closeTab(.preview(Self.first))], from: session, layout: layout) == [tabs[1]])
        #expect(PreviewTabs.removingClosed(by: [.closeTab(.preview(Self.fresh))], from: session, layout: layout) == tabs)
        #expect(PreviewTabs.removingClosed(by: [.setCollapsed(.side, true)], from: session, layout: layout) == tabs)
        let alone = Self.session(tabs: [tabs[0]], layout: layout)
        #expect(PreviewTabs.removingClosed(by: [.closeTab(.preview(Self.first))], from: alone, layout: layout) == nil)
    }

    @Test func loadingDropsTabsTheLayoutDoesntPlaceAndSurfacesWithoutATab() {
        let ghost = PreviewTabID(host: Self.host, local: "ghost")
        var layout = Self.session().effectiveLayout
        layout.side = [.preview(Self.first), .preview(ghost)]
        let tabs = [PreviewTab(id: Self.first, path: "a.md"), PreviewTab(id: Self.fresh, path: "b.md")]
        let loaded = PreviewTabs.loaded(Self.session(tabs: tabs, layout: layout))
        #expect(loaded.previewTabs == [tabs[0]])
        #expect(loaded.layout?.side == [.preview(Self.first)])
        // No stored layout: the default places no preview, so every tab goes.
        #expect(PreviewTabs.loaded(Self.session(tabs: tabs)).previewTabs == nil)
        let plain = Self.session()
        #expect(PreviewTabs.loaded(plain) == plain)
    }
}

private extension PreviewTab {
    var local: String { id.local }
}
