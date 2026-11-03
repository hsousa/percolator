import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
import WebKit
@testable import Percolator_Dev

@MainActor @Suite struct BrowserSceneTests {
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
