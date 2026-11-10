import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSceneTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let tab = BrowserTabID(host: host, local: "b")

    static func session(layout: SessionLayout, url: String = "") -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: layout, browserTabs: [BrowserTab(id: tab, url: url)]
        )
    }

    /// #265: a tab drag's state is set by `beginTabDrag` and cleared by every end (drop/cancel, watchdog, host switch);
    /// the browser surfaces need no cover (the CEF surface is a layer-hosting view, not a web view).
    @Test func everyTabDragEndClearsTheDragState() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.tabDragWatchInterval = .seconds(3600)

        scene.beginTabDrag(.diff, from: .main)
        #expect(scene.draggedTab == .diff)
        scene.endTabDrag()
        #expect(scene.draggedTab == nil)
        #expect(scene.tabDrag == nil)

        scene.beginTabDrag(.diff, from: .main)
        scene.mouseIsDown = { false }
        while scene.tickTabDragWatch() {}
        #expect(scene.draggedTab == nil)

        scene.mouseIsDown = { true }
        scene.beginTabDrag(.diff, from: .main)
        #expect(scene.draggedTab == .diff)
        scene.selectHost(.remote("studio"))
        #expect(scene.draggedTab == nil)
    }

    @Test func theFocusHandlerFocusesTheTab() {
        let scene = SceneModel()
        let session = Self.session(layout: SessionLayout(main: [.agent(Self.agent)], side: [.browser(Self.tab)], sideCollapsed: false))
        scene.browserFocusHandler(Self.tab) { session }()
        #expect(scene.focusedSurface(in: session) == .browser(Self.tab))
    }

    @Test func theFocusHandlerHoldsTheSceneWeakly() {
        weak var weakScene: SceneModel?
        var handler: (@MainActor () -> Void)?
        do {
            let scene = SceneModel()
            handler = scene.browserFocusHandler(Self.tab) { nil }
            weakScene = scene
        }
        #expect(weakScene == nil)
        handler?()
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

    /// D1's probe: only a remote media tab (#317) of the session's own tabs, shown in this window, counts.
    @Test func aSessionHoldsAShownBrowserPageOnlyWhileOneOfItsMediaTabsShows() {
        let scene = SceneModel()
        let session = Self.session(layout: SessionLayout(side: [.browser(Self.tab)], sideCollapsed: false))
        #expect(!scene.holdsShownBrowserPage(in: session))
        scene.mediaTabAppeared(Self.tab)
        #expect(scene.holdsShownBrowserPage(in: session))
        #expect(!scene.holdsShownBrowserPage(in: nil))
        var other = session
        other.browserTabs = [BrowserTab(id: BrowserTabID(host: Self.host, local: "other"), url: "")]
        #expect(!scene.holdsShownBrowserPage(in: other), "another session's tabs")
    }
}
