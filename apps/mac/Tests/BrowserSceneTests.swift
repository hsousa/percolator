import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
import WebKit
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSceneTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let tab = BrowserTabID(host: host, local: "b")

    static func session(layout: SessionLayout) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: layout, browserTabs: [BrowserTab(id: tab, url: "")]
        )
    }

    static func page(_ id: BrowserTabID = tab) -> BrowserPage {
        BrowserPage(tabID: id, dataStore: .nonPersistent(), report: { _ in }, visited: { _, _ in }, openExternally: { _ in })
    }

    @Test func aWindowKeepsOnePagePerTabUntilTheTabIsGone() {
        let scene = SceneModel()
        let first = scene.browserPage(for: Self.tab) { Self.page() }
        #expect(scene.browserPage(for: Self.tab) { Self.page() } === first)
        #expect(scene.existingBrowserPage(Self.tab) === first)
        scene.keepBrowserPages([Self.tab])
        #expect(scene.existingBrowserPage(Self.tab) === first)
        scene.keepBrowserPages([])
        #expect(scene.existingBrowserPage(Self.tab) == nil)
    }

    /// Puts the page's container in a window, as a shown tab's is.
    static func show(_ page: BrowserPage) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(page.container)
        return window
    }

    /// #265: while a tab drag lasts every on-screen page of the window is covered (an empty page at once), also one made
    /// mid-drag; every end (drop/cancel, watchdog, host switch) uncovers them all.
    @Test func everyPageIsCoveredWhileATabDragLastsAndUncoveredOnEveryEnd() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.tabDragWatchInterval = .seconds(3600)
        let page = scene.browserPage(for: Self.tab) { Self.page() }
        let window = Self.show(page)
        defer { window.close() }
        #expect(page.isInWindow)
        #expect(page.dragCover == .none)

        scene.beginTabDrag(.diff, from: .main)
        #expect(page.dragCover == .shown(nil))
        let later = BrowserTabID(host: Self.host, local: "c")
        let laterPage = scene.browserPage(for: later) { Self.page(later) }
        #expect(laterPage.dragCover == .shown(nil))
        scene.endTabDrag()
        #expect(page.dragCover == .none)
        #expect(laterPage.dragCover == .none)
        #expect(scene.browserPage(for: BrowserTabID(host: Self.host, local: "d")) { Self.page() }.dragCover == .none)

        scene.beginTabDrag(.diff, from: .main)
        scene.mouseIsDown = { false }
        while scene.tickTabDragWatch() {}
        #expect(page.dragCover == .none)

        scene.mouseIsDown = { true }
        scene.beginTabDrag(.diff, from: .main)
        #expect(page.dragCover == .shown(nil))
        scene.selectHost(.remote("studio"))
        #expect(page.dragCover == .none)
    }

    /// #265: a page whose tab isn't shown (container in no window) is never covered: no snapshot wakes its web content.
    @Test func aPageNotOnScreenStaysUncoveredDuringADrag() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.tabDragWatchInterval = .seconds(3600)
        let shown = scene.browserPage(for: Self.tab) { Self.page() }
        let window = Self.show(shown)
        defer { window.close() }
        let hiddenID = BrowserTabID(host: Self.host, local: "hidden")
        let hidden = scene.browserPage(for: hiddenID) { Self.page(hiddenID) }
        #expect(!hidden.isInWindow)

        scene.beginTabDrag(.diff, from: .main)
        #expect(shown.dragCover == .shown(nil))
        #expect(hidden.dragCover == .none)
        scene.endTabDrag()
        #expect(shown.dragCover == .none)
        #expect(hidden.dragCover == .none)
    }

    /// #265: a loaded page keeps its web view until its snapshot or the wait's end; a later snapshot still replaces the
    /// plain surface; nothing changes without a drag or once a snapshot shows.
    @Test func aDragCoverWaitsForTheSnapshotThenNeverFlashesBack() {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        let other = NSImage(size: NSSize(width: 2, height: 2))
        #expect(BrowserDragCover.begin(showsPage: true) == .pending)
        #expect(BrowserDragCover.begin(showsPage: false) == .shown(nil))
        #expect(BrowserDragCover.pending.arriving(image) == .shown(image))
        #expect(BrowserDragCover.pending.arriving(nil) == .shown(nil))
        #expect(BrowserDragCover.shown(nil).arriving(image) == .shown(image))
        #expect(BrowserDragCover.shown(nil).arriving(nil) == .shown(nil))
        #expect(BrowserDragCover.shown(image).arriving(nil) == .shown(image))
        #expect(BrowserDragCover.shown(image).arriving(other) == .shown(image))
        #expect(BrowserDragCover.none.arriving(image) == .none)
    }

    @Test func aClosedWindowsSceneAndItsPagesAreFreed() {
        weak var weakScene: SceneModel?
        weak var weakPage: BrowserPage?
        do {
            let scene = SceneModel()
            let session = Self.session(layout: SessionLayout(side: [.browser(Self.tab)], sideCollapsed: false))
            let page = scene.browserPage(for: Self.tab) { Self.page() }
            page.webView.onFocus = scene.browserFocusHandler(Self.tab) { session }
            weakScene = scene
            weakPage = page
        }
        #expect(weakScene == nil)
        #expect(weakPage == nil)
    }

    @Test func theFocusHandlerFocusesTheTab() {
        let scene = SceneModel()
        let session = Self.session(layout: SessionLayout(main: [.agent(Self.agent)], side: [.browser(Self.tab)], sideCollapsed: false))
        scene.browserFocusHandler(Self.tab) { session }()
        #expect(scene.focusedSurface(in: session) == .browser(Self.tab))
    }

    @Test func pagesAreNotSharedBetweenWindows() {
        let one = SceneModel().browserPage(for: Self.tab) { Self.page() }
        let two = SceneModel().browserPage(for: Self.tab) { Self.page() }
        #expect(one !== two)
    }

    @Test func theFocusedSurfaceIsTheVisibleRememberedFocusElseMainsSelection() {
        let session = Self.session(layout: SessionLayout(main: [.agent(Self.agent)], side: [.browser(Self.tab)], sideCollapsed: false))
        let scene = SceneModel()
        scene.select(.agent(Self.agent), in: session)
        #expect(scene.focusedSurface(in: session) == .agent(Self.agent))
        scene.select(.browser(Self.tab), in: session)
        #expect(scene.focusedSurface(in: session) == .browser(Self.tab))
        #expect(scene.hasFocus(.browser(Self.tab), in: session))
        var collapsed = session
        collapsed.layout?.sideCollapsed = true
        #expect(scene.focusedSurface(in: collapsed) == .agent(Self.agent))
    }

    @Test func willOpenSelectsAndFocusesATabStillOnItsWay() {
        let scene = SceneModel()
        let before = Self.session(layout: SessionLayout(main: [.agent(Self.agent)]))
        scene.willOpen(.browser(Self.tab), in: .side, session: before.id)
        let after = Self.session(layout: SessionLayout(main: [.agent(Self.agent)], side: [.browser(Self.tab)], sideCollapsed: false))
        #expect(scene.state.selection(in: after).side == .browser(Self.tab))
        #expect(scene.focusedSurface(in: after) == .browser(Self.tab))
    }

    /// A page dropped by `keepBrowserPages` is closed: its forwarding leases are released (tab closed, window closed, host switched).
    @Test func droppingAPageReleasesItsForwardLeases() async throws {
        let forwards = PortForwards(source: { nil })
        let forwarding = TabForwarding(forwards: forwards)
        _ = try await forwarding.target(for: URL(string: "http://localhost:3000/")!)
        #expect(await forwards.activeRemotePorts == [3000])
        let scene = SceneModel()
        _ = scene.browserPage(for: Self.tab) {
            BrowserPage(
                tabID: Self.tab, dataStore: .nonPersistent(), forwarding: forwarding, hostName: { "Studio" },
                report: { _ in }, visited: { _, _ in }, openExternally: { _ in }
            )
        }
        scene.keepBrowserPages([Self.tab])
        #expect(await forwards.activeRemotePorts == [3000], "a page still kept keeps its leases")
        scene.keepBrowserPages([])
        for _ in 0..<200 where !(await forwards.activeRemotePorts.isEmpty) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await forwards.activeRemotePorts.isEmpty)
        await forwards.closeAll()
    }

    /// D1's probe: only a page of the session's own tabs whose container is in a window counts.
    @Test func aSessionHoldsAShownBrowserPageOnlyWhileOneIsInAWindow() {
        let scene = SceneModel()
        let session = Self.session(layout: SessionLayout(side: [.browser(Self.tab)], sideCollapsed: false))
        #expect(!scene.holdsShownBrowserPage(in: session), "no page made yet")
        let page = scene.browserPage(for: Self.tab) { Self.page() }
        #expect(!scene.holdsShownBrowserPage(in: session), "a page off screen")
        let window = Self.show(page)
        defer { window.close() }
        #expect(scene.holdsShownBrowserPage(in: session))
        #expect(!scene.holdsShownBrowserPage(in: nil))
        var other = session
        other.browserTabs = [BrowserTab(id: BrowserTabID(host: Self.host, local: "other"), url: "")]
        #expect(!scene.holdsShownBrowserPage(in: other), "another session's tabs")
    }

    @Test func aNewPageIsInspectableEmptyAndAsksForAddressFocusOnRequest() {
        let page = Self.page()
        #expect(page.webView.isInspectable)
        page.follow(BrowserTab(id: Self.tab, url: ""))
        #expect(page.url == nil)
        #expect(page.failure == nil)
        page.focusAddress()
        #expect(page.addressFocusRequests == 1)
    }
}
