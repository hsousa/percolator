import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct BrowserTabsTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let first = BrowserTabID(host: host, local: "b1")
    static let fresh = BrowserTabID(host: host, local: "b2")

    static func session(tabs: [BrowserTab]? = nil, layout: SessionLayout? = nil) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), layout: layout, browserTabs: tabs
        )
    }

    private func code(_ body: () throws -> Void) -> ProtocolError.Code? {
        do { try body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func openingAddsATabAtTheEndOfTheSideRegionAndShowsIt() throws {
        let (session, id) = try BrowserTabs.open(url: "http://localhost:5173/", region: .side, in: Self.session(), newID: Self.fresh)
        #expect(id == Self.fresh)
        #expect(session.browserTabs == [BrowserTab(id: Self.fresh, url: "http://localhost:5173/")])
        #expect(session.layout?.side == [.browser(Self.fresh)])
        #expect(session.layout?.sideCollapsed == false)
        #expect(session.layout?.main == [.agent(Self.agent)])
    }

    @Test func openingIntoACollapsedBottomShowsIt() throws {
        let (session, _) = try BrowserTabs.open(url: "", region: .bottom, in: Self.session(), newID: Self.fresh)
        #expect(session.layout?.bottom == [.browser(Self.fresh)])
        #expect(session.layout?.bottomCollapsed == false)
    }

    @Test func theURLOfAPlacedTabReusesItWhereItIs() throws {
        let tab = BrowserTab(id: Self.first, url: "http://localhost:5173/", title: "Vite")
        let layout = SessionLayout(main: [.agent(Self.agent), .browser(Self.first)])
        let before = Self.session(tabs: [tab], layout: layout)
        let (session, id) = try BrowserTabs.open(url: tab.url, region: .side, in: before, newID: Self.fresh)
        #expect(id == Self.first)
        #expect(session == before)
    }

    @Test func aReusedTabThatIsNotPlacedGoesToTheRegion() throws {
        let tab = BrowserTab(id: Self.first, url: "http://localhost:5173/")
        let (session, id) = try BrowserTabs.open(url: tab.url, region: .main, in: Self.session(tabs: [tab]), newID: Self.fresh)
        #expect(id == Self.first)
        #expect(session.browserTabs == [tab])
        #expect(session.layout?.main == [.agent(Self.agent), .browser(Self.first)])
    }

    /// #666: the person moved the session's browser tab to side; a new address without a region (agent tools drop theirs
    /// while browser tabs are open) puts the new tab beside it, never back in main. A named region (the person's) wins.
    @Test func aNewTabJoinsTheRegionHoldingTheSessionsOtherBrowserTabs() throws {
        let tab = BrowserTab(id: Self.first, url: "http://127.0.0.1:8765/")
        let layout = SessionLayout(main: [.agent(Self.agent)], side: [.browser(Self.first)], sideCollapsed: false)
        let before = Self.session(tabs: [tab], layout: layout)
        let (joined, id) = try BrowserTabs.open(url: "http://127.0.0.1:8765/?v=2", region: nil, in: before, newID: Self.fresh)
        #expect(id == Self.fresh)
        #expect(joined.layout?.side == [.browser(Self.first), .browser(Self.fresh)])
        #expect(joined.layout?.main == [.agent(Self.agent)])
        let (named, _) = try BrowserTabs.open(url: "http://127.0.0.1:8765/?v=2", region: .main, in: before, newID: Self.fresh)
        #expect(named.layout?.main == [.agent(Self.agent), .browser(Self.fresh)])
    }

    @Test func withoutARegionTheFirstTabGoesToSide() throws {
        let (session, _) = try BrowserTabs.open(url: "", region: nil, in: Self.session(), newID: Self.fresh)
        #expect(session.layout?.side == [.browser(Self.fresh)])
        #expect(session.layout?.sideCollapsed == false)
    }

    @Test func aNewTabIsNeverReused() throws {
        let (once, _) = try BrowserTabs.open(url: "", region: .side, in: Self.session(), newID: Self.first)
        let (twice, id) = try BrowserTabs.open(url: "", region: .side, in: once, newID: Self.fresh)
        #expect(id == Self.fresh)
        #expect(twice.browserTabs?.map(\.id) == [Self.first, Self.fresh])
        #expect(twice.layout?.side == [.browser(Self.first), .browser(Self.fresh)])
    }

    @Test func onlyWebAddressesOpen() {
        let long = "https://example.com/" + String(repeating: "a", count: BrowserTabs.maxURLBytes)
        let refused = [
            "javascript:alert(1)", "ftp://example.com", "localhost:5173", "http://", "about:blank", long,
            // ADR 0022: only Chromium's canonical local-file form (empty host, absolute path) is a file page.
            "file://server/share/x.html", "file://localhost/tmp/a.html", "file:/tmp/a.html", "file:tmp/a.html", "file://",
        ]
        for url in refused {
            #expect(code { _ = try BrowserTabs.open(url: url, region: .side, in: Self.session(), newID: Self.fresh) } == .invalidRequest, "\(url)")
        }
    }

    /// ADR 0022 (#929): a local file is a browser page; reopening the same file reuses its tab; the host's commits of file
    /// pages (a link to a sibling page) are stored; a file page has no origin, so no favicon carries over.
    @Test func aLocalFilePageOpensReusesItsTabAndCommits() throws {
        let page = "file:///tmp/mock%20dir/index.html"
        let (opened, id) = try BrowserTabs.open(url: page, region: nil, in: Self.session(), newID: Self.fresh)
        #expect(id == Self.fresh)
        #expect(opened.browserTabs == [BrowserTab(id: Self.fresh, url: page)])
        let (again, reused) = try BrowserTabs.open(url: page, region: nil, in: opened, newID: Self.first)
        #expect(reused == Self.fresh)
        #expect(again == opened)
        let moved = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.fresh, url: "file:///tmp/mock%20dir/about.html"), in: opened)
        #expect(moved.browserTabs?.first?.url == "file:///tmp/mock%20dir/about.html")
        #expect(BrowserTabs.origin(of: page) == nil)
    }

    /// The daemon builds a file URL with Foundation, the host commits Chromium's spelling of it: one file, one tab.
    @Test func aLocalFileReopensItsTabHoweverItsURLIsEscaped() throws {
        let chromium = BrowserTab(id: Self.first, url: "file:///tmp/a%20[x].html")
        let foundation = URL(filePath: "/tmp/a [x].html").absoluteString
        #expect(foundation != chromium.url)
        let (_, reused) = try BrowserTabs.open(url: foundation, region: nil, in: Self.session(tabs: [chromium]), newID: Self.fresh)
        #expect(reused == Self.first)
        let other = BrowserTab(id: Self.first, url: "file:///tmp/a%20[y].html")
        let (_, fresh) = try BrowserTabs.open(url: foundation, region: nil, in: Self.session(tabs: [other]), newID: Self.fresh)
        #expect(fresh == Self.fresh)
    }

    @Test func aSessionHoldsAtMostMaxTabs() {
        let tabs = (0..<BrowserTabs.maxTabs).map { BrowserTab(id: BrowserTabID(host: Self.host, local: "t\($0)"), url: "") }
        #expect(code { _ = try BrowserTabs.open(url: "", region: .side, in: Self.session(tabs: tabs), newID: Self.fresh) } == .invalidRequest)
    }

    @Test func updateStoresTheURLAndATrimmedCappedTitle() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/a", title: "old")])
        let updated = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a", title: "  Docs \n"), in: session)
        #expect(updated.browserTabs == [BrowserTab(id: Self.first, url: "https://example.com/a", title: "Docs")])
        let long = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a", title: String(repeating: "x", count: 600)), in: session)
        #expect(long.browserTabs?.first?.title?.count == BrowserTabs.maxTitleCharacters)
        let shown = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/b", title: "old")])
        let cleared = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/b", title: "   "), in: shown)
        #expect(cleared.browserTabs?.first?.title == nil)
    }

    @Test func aCommitMovesTheTabAndClearsItsTitle() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/a", title: "A")])
        let moved = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/b"), in: session)
        #expect(moved.browserTabs == [BrowserTab(id: Self.first, url: "https://example.com/b")])
    }

    /// A page moving its `#anchor` as it scrolls commits the same document and gets no new title: it keeps the one it
    /// has, so a tab's title doesn't drop to the host on every scroll. Any other commit is a new document.
    @Test func aFragmentOnlyCommitKeepsTheTitle() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/a#top", title: "A")])
        let hash = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a#pricing"), in: session)
        #expect(hash.browserTabs?.first?.title == "A")
        #expect(hash.browserTabs?.first?.url == "https://example.com/a#pricing")
        let bare = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a"), in: session)
        #expect(bare.browserTabs?.first?.title == "A")
        let path = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/b#pricing"), in: session)
        #expect(path.browserTabs?.first?.title == nil)
    }

    /// Linear and Jira move one issue between its addresses without a new title (#1618); another issue is another page.
    @Test(arguments: [
        ("https://linear.app/acme/issue/ENG-1", "https://linear.app/acme/issue/ENG-1/crash", "https://linear.app/acme/issue/ENG-2"),
        ("https://acme.atlassian.net/browse/ENG-1", "https://acme.atlassian.net/browse/ENG-1?focusedCommentId=3", "https://acme.atlassian.net/jira/your-work"),
    ])
    func anotherAddressOfTheSameIssueKeepsTheTitle(_ url: String, same: String, other: String) throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: url, title: "A")])
        let moved = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: same), in: session)
        #expect(moved.browserTabs?.first?.title == "A" && moved.browserTabs?.first?.url == same)
        #expect(try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: other), in: session).browserTabs?.first?.title == nil)
    }

    @Test func aTitleForAnotherURLThanTheTabsIsIgnored() throws {
        // Window 1 reported /a's title after window 2's commit of /b reached the daemon: the tab stays on /b.
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/b", title: "B")])
        let stale = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a", title: "A"), in: session)
        #expect(stale == session)
    }

    @Test func updateRefusesAnUnknownTabAndAnEmptyURL() {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "")])
        #expect(code { _ = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.fresh, url: "https://example.com"), in: session) } == .notFound)
        #expect(code { _ = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: ""), in: session) } == .invalidRequest)
    }

    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1])
    static let otherPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 2])

    @Test func aFaviconForThePageTheTabShowsIsStoredAndNilClearsIt() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/a", title: "A")])
        let set = try BrowserTabs.setFavicon(Self.png, pageURL: "https://example.com/a", of: Self.first, in: session)
        #expect(set.browserTabs == [BrowserTab(id: Self.first, url: "https://example.com/a", title: "A", favicon: Self.png)])
        #expect(try BrowserTabs.setFavicon(Self.png, pageURL: "https://example.com/a", of: Self.first, in: set) == set)
        let cleared = try BrowserTabs.setFavicon(nil, pageURL: "https://example.com/a", of: Self.first, in: set)
        #expect(cleared == session)
    }

    @Test func aFaviconForAnotherPageOfTheSameOriginIsStoredButAnotherOriginsIsStale() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/b")])
        // The host reported it for /a after /b (same site, same icon) committed: still the site's icon.
        let same = try BrowserTabs.setFavicon(Self.png, pageURL: "HTTPS://Example.com:443/a", of: Self.first, in: session)
        #expect(same.browserTabs?.first?.favicon == Self.png)
        for url in ["https://other.example/b", "http://example.com/b", "https://example.com:8443/b", "not a url", ""] {
            #expect(try BrowserTabs.setFavicon(Self.otherPNG, pageURL: url, of: Self.first, in: same) == same, "\(url)")
        }
    }

    @Test func aFaviconForAnUnknownTabOrNotAPNGIsRefused() {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/")])
        #expect(code { _ = try BrowserTabs.setFavicon(Self.png, pageURL: "https://example.com/", of: Self.fresh, in: session) } == .notFound)
        #expect(code { _ = try BrowserTabs.setFavicon(Data("GIF89a".utf8), pageURL: "https://example.com/", of: Self.first, in: session) } == .invalidRequest)
    }

    @Test func aCommitToAnotherOriginClearsTheFaviconASameOriginCommitKeepsIt() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "https://example.com/a", favicon: Self.png)])
        let same = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/b?q=1"), in: session)
        #expect(same.browserTabs?.first?.favicon == Self.png)
        for url in ["https://other.example/a", "http://example.com/a", "https://example.com:8443/a", "https://sub.example.com/a"] {
            let moved = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: url), in: session)
            #expect(moved.browserTabs?.first?.favicon == nil, "\(url)")
        }
        let titled = try BrowserTabs.update(BrowserTabs.Update(tabID: Self.first, url: "https://example.com/a", title: "A"), in: session)
        #expect(titled.browserTabs?.first?.favicon == Self.png)
    }

    @Test func closingRemovesTheTabUnlessTheBatchShowsItAgain() {
        let other = BrowserTabID(host: Self.host, local: "b3")
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: ""), BrowserTab(id: other, url: "")])
        let closedLayout = SessionLayout(side: [.browser(other)])
        #expect(BrowserTabs.removingClosed(by: [.closeTab(.browser(Self.first))], from: session, layout: closedLayout) == [BrowserTab(id: other, url: "")])
        let reopened = SessionLayout(main: [.browser(Self.first)], side: [.browser(other)])
        let ops: [LayoutOp] = [.closeTab(.browser(Self.first)), .openTab(.browser(Self.first), in: .main, at: nil)]
        #expect(BrowserTabs.removingClosed(by: ops, from: session, layout: reopened) == session.browserTabs)
        let last = Self.session(tabs: [BrowserTab(id: Self.first, url: "")])
        #expect(BrowserTabs.removingClosed(by: [.closeTab(.browser(Self.first))], from: last, layout: SessionLayout()) == nil)
    }

    @Test func theLayoutEngineOpensOnlyAnExistingBrowserTab() throws {
        let session = Self.session(tabs: [BrowserTab(id: Self.first, url: "")])
        let layout = try LayoutEngine.apply(.openTab(.browser(Self.first), in: .side, at: nil), to: SessionLayout(), in: session)
        #expect(layout.side == [.browser(Self.first)])
        #expect(code { _ = try LayoutEngine.apply(.openTab(.browser(Self.fresh), in: .side, at: nil), to: SessionLayout(), in: session) } == .notFound)
    }
}
