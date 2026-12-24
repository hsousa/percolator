import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #1502: the focused region (the tinted tab bar) is where the keys go: a view taking first responder focuses its region,
/// choosing a region moves first responder into it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct RegionFocusTests {
    typealias F = HostScopeFixtures
    typealias W = WorkspaceBodyRunTests

    final class KeyView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    static let layout = SessionLayout(
        main: [.agent(W.agent)], bottom: [.terminal(W.terminal)], side: [.files, .diff], bottomCollapsed: false, sideCollapsed: false)

    static func session(_ layout: SessionLayout = layout) -> Session {
        var session = W.session()
        session.layout = layout
        return session
    }

    /// A window with one key view per region, a small one beside the side's, and the anchor over a store holding `session`.
    @MainActor struct Hosted {
        let app: AppModel
        let scene: SceneModel
        let window: TestWindow
        let anchor: RegionFocusView
        let frames: TabDropFrames
        let clock: ManualClock
        let views: [LayoutRegion: KeyView]
        let session: Session

        /// What the workspace's next pass hands the view.
        func pass() {
            anchor.update(sessionID: session.id, focused: scene.focusedSurface(in: session), scene: scene, store: app.store, frames: frames)
        }

        var focused: LayoutRegion { scene.focusedRegion(in: session.id, layout: session.effectiveLayout) }

        func close() async {
            window.orderOut(nil)
            window.contentView = nil
            await app.hosts.stopAll()
        }
    }

    func hosted(_ session: Session = session()) async -> Hosted {
        let app = AppModel(options: F.options(), hosts: F.hosts(local: W.Connector(link: W.Link(session: session))))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        let frames = TabDropFrames()
        frames.row = CGRect(x: 0, y: 0, width: 900, height: 600)
        frames.column = CGRect(x: 0, y: 0, width: 600, height: 600)
        frames.bottom = CGRect(x: 0, y: 400, width: 600, height: 200)
        frames.side = CGRect(x: 606, y: 0, width: 294, height: 600)
        let content = FlippedView(frame: frames.row)
        let views: [LayoutRegion: KeyView] = [
            .main: KeyView(frame: CGRect(x: 0, y: 32, width: 600, height: 300)),
            .bottom: KeyView(frame: CGRect(x: 0, y: 432, width: 600, height: 168)),
            .side: KeyView(frame: CGRect(x: 606, y: 100, width: 294, height: 500)),
        ]
        content.addSubview(KeyView(frame: CGRect(x: 610, y: 40, width: 100, height: 20)))
        views.values.forEach(content.addSubview)
        let clock = ManualClock()
        let anchor = RegionFocusView(
            sessionID: session.id, focused: scene.focusedSurface(in: session), scene: scene, store: app.store, frames: frames, clock: clock)
        content.addSubview(anchor)
        let window = TestWindow(size: content.frame.size)
        window.contentView = content
        window.showKey()
        return Hosted(app: app, scene: scene, window: window, anchor: anchor, frames: frames, clock: clock, views: views, session: session)
    }

    @Test func aViewTakingTheKeyboardFocusesItsRegion() async throws {
        let hosted = await hosted()
        #expect(hosted.focused == .main)
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await F.eventually { hosted.focused == .side })
        #expect(hosted.scene.focusedSurface(in: hosted.session) == .files, "the region's shown tab")
        hosted.window.makeFirstResponder(hosted.views[.bottom])
        #expect(await F.eventually { hosted.focused == .bottom })
        await hosted.close()
    }

    @Test func focusOutsideEveryRegionKeepsTheLastOne() async {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await F.eventually { hosted.focused == .side })
        hosted.window.makeFirstResponder(nil)
        hosted.anchor.responderChanged()
        #expect(hosted.focused == .side)
        await hosted.close()
    }

    @Test func aFocusCommandMovesTheKeyboardAndAHiddenRegionBeeps() async {
        let hosted = await hosted()
        var beeps = 0
        var actions = SceneActions(scene: hosted.scene, store: hosted.app.store)
        actions.beep = { beeps += 1 }
        hosted.window.makeFirstResponder(hosted.views[.main])
        actions.focusRegion(.right)
        #expect(hosted.focused == .side)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.side] }, "the largest view, not the toolbar's")
        actions.focusRegion(.left)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.main] })
        actions.focusRegion(.down)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.bottom] })
        #expect(beeps == 0)
        actions.focusRegion(.down)
        #expect(beeps == 1 && hosted.focused == .bottom)
        await hosted.close()
    }

    /// The Diff is focused through SwiftUI: it is asked, and no other region keeps the keys.
    @Test func aSwiftUIFocusedSurfaceIsAskedToTakeTheKeyboard() async {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(hosted.views[.main])
        hosted.scene.select(.diff, in: hosted.session)
        #expect(await F.eventually { hosted.scene.surfaceFocusRequests[.diff] == 1 })
        #expect(hosted.window.firstResponder === hosted.window)
        #expect(hosted.focused == .side)
        await hosted.close()
    }

    @Test func aClickInABodyMovesFocusUnlessTheClickOpenedATab() async {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(hosted.views[.main])
        hosted.scene.setFocus(.agent(W.agent), in: hosted.session)
        hosted.anchor.clicked(.side, rememberedAtClick: .terminal(W.terminal))
        #expect(hosted.focused == .main, "something claimed focus since the click")
        hosted.anchor.clicked(.side, rememberedAtClick: .agent(W.agent))
        #expect(hosted.focused == .side)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.side] })
        await hosted.close()
    }

    @Test func theTabBarAndTheGuttersAreNoBody() async {
        let hosted = await hosted()
        let layout = hosted.session.effectiveLayout
        #expect(hosted.anchor.bodyRegion(at: CGPoint(x: 10, y: 10), in: layout) == nil)
        #expect(hosted.anchor.bodyRegion(at: CGPoint(x: 10, y: 50), in: layout) == .main)
        #expect(hosted.anchor.bodyRegion(at: CGPoint(x: 10, y: 397), in: layout) == nil, "the resize handle")
        #expect(hosted.anchor.bodyRegion(at: CGPoint(x: 10, y: 440), in: layout) == .bottom)
        #expect(hosted.anchor.bodyRegion(at: CGPoint(x: 700, y: 440), in: layout) == .side)
        await hosted.close()
    }

    /// The focused surface changing by itself (a tab opened, another session) takes the keys from a region or from nowhere,
    /// never from the sidebar.
    @Test func theKeyboardFollowsAChangeOfTheFocusedSurfaceButNotOutOfTheSidebar() async throws {
        let hosted = await hosted()
        let sidebar = KeyView(frame: CGRect(x: -200, y: 0, width: 190, height: 600))
        hosted.window.contentView?.addSubview(sidebar)
        hosted.window.makeFirstResponder(sidebar)
        hosted.scene.setFocus(.files, in: hosted.session)
        hosted.pass()
        #expect(await staysFalse(for: .milliseconds(100)) { hosted.window.firstResponder !== sidebar })
        hosted.window.makeFirstResponder(hosted.views[.side])
        hosted.scene.setFocus(.terminal(W.terminal), in: hosted.session)
        hosted.pass()
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.bottom] })
        await hosted.close()
    }

    /// Its tab closed or its region hidden: the keys go to the surface focused now; let go on purpose they stay nowhere.
    @Test func theKeysOfARemovedViewGoToTheFocusedSurface() async throws {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await F.eventually { hosted.focused == .side })
        hosted.window.makeFirstResponder(nil)
        #expect(await staysFalse(for: .milliseconds(100)) { hosted.window.firstResponder !== hosted.window })
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await staysFalse(for: .milliseconds(50)) { hosted.window.firstResponder === hosted.window })
        hosted.scene.setFocus(.agent(W.agent), in: hosted.session)
        try #require(hosted.views[.side]).removeFromSuperview()
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.main] })
        await hosted.close()
    }

    /// Files' tree, a simulator's device: the surface gets the keys once it has a view for them, unless the person moved on.
    @Test func aSurfaceStillLoadingGetsTheKeysWhenItIsReady() async throws {
        let hosted = await hosted()
        let side = try #require(hosted.views[.side])
        side.isHidden = true
        hosted.window.contentView?.subviews.first { $0.frame.height == 20 }?.isHidden = true
        hosted.window.makeFirstResponder(hosted.views[.main])
        hosted.scene.select(.files, in: hosted.session)
        await hosted.clock.waitForSleepers()
        #expect(hosted.window.firstResponder === hosted.window, "not a region that isn't tinted")
        side.isHidden = false
        hosted.clock.advance(by: RegionFocusView.retry)
        #expect(await F.eventually { hosted.window.firstResponder === side })
        await hosted.close()
    }

    @Test func aClickTakesTheKeysBackFromTheSidebarOnly() async {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(nil)
        hosted.anchor.clicked(.main, rememberedAtClick: nil)
        #expect(await staysFalse(for: .milliseconds(100)) { hosted.window.firstResponder !== hosted.window }, "a card's own keys")
        let sidebar = KeyView(frame: CGRect(x: -200, y: 0, width: 190, height: 600))
        hosted.window.contentView?.addSubview(sidebar)
        hosted.window.makeFirstResponder(sidebar)
        hosted.anchor.clicked(.main, rememberedAtClick: nil)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.main] })
        await hosted.close()
    }

    @Test func aRegionGivesTheKeysBackToTheViewThatHadThem() async throws {
        let hosted = await hosted()
        let small = try #require(hosted.window.contentView?.subviews.first { $0.frame.height == 20 })
        hosted.window.makeFirstResponder(small)
        #expect(await F.eventually { hosted.focused == .side })
        hosted.scene.select(.agent(W.agent), in: hosted.session)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.views[.main] })
        hosted.scene.select(.files, in: hosted.session)
        #expect(await F.eventually { hosted.window.firstResponder === small })
        await hosted.close()
    }

    /// A docked Web Inspector larger than the page beside it: the tab's page still gets the keys.
    @Test func aBrowserTabGivesTheKeysToThePageNotItsInspector() async throws {
        let hosted = await hosted()
        hosted.window.makeFirstResponder(hosted.views[.main])
        try #require(hosted.views[.side]).isHidden = true
        hosted.window.contentView?.subviews.first { $0.frame.height == 20 }?.isHidden = true
        let actions = BrowserRemoteSurfaceView.Actions(send: { _ in }, copySelection: { _ in nil })
        let page = BrowserRemoteSurfaceView(viewport: BrowserRemoteViewport(), actions: actions)
        page.frame = CGRect(x: 606, y: 100, width: 294, height: 100)
        let inspector = BrowserRemoteSurfaceView(viewport: BrowserRemoteViewport(), actions: actions, surface: .inspector)
        inspector.frame = CGRect(x: 606, y: 200, width: 294, height: 400)
        [page, inspector].forEach { hosted.window.contentView?.addSubview($0) }
        hosted.scene.select(.files, in: hosted.session)
        #expect(await F.eventually { hosted.window.firstResponder === page })
        await hosted.close()
    }

    /// A request's card takes the keys while no field has them: choosing its agent never puts them in the composer.
    @Test func anAgentWithAPendingRequestLeavesTheKeysToItsCard() async throws {
        var session = Self.session()
        let index = try #require(session.agents.firstIndex { $0.id == W.agent })
        session.agents[index].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
        let hosted = await hosted(session)
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await F.eventually { hosted.focused == .side })
        hosted.scene.select(.agent(W.agent), in: hosted.session)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.window })
        #expect(await staysFalse(for: .milliseconds(100)) { hosted.window.firstResponder !== hosted.window })
        #expect(hosted.focused == .main)
        await hosted.close()
    }

    /// ADR 0056: the agent's own request counts, also behind another agent's.
    @Test func anAgentWaitingBehindAnotherLeavesTheKeysToItsCard() async throws {
        var session = Self.session()
        let index = try #require(session.agents.firstIndex { $0.id == W.agent })
        session.agents[index].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
        var other = session.agents[index]
        other.id = AgentID(host: W.agent.host, local: "waits-first")
        session.agents.insert(other, at: 0)
        let hosted = await hosted(session)
        hosted.window.makeFirstResponder(hosted.views[.side])
        #expect(await F.eventually { hosted.focused == .side })
        hosted.scene.select(.agent(W.agent), in: hosted.session)
        #expect(await F.eventually { hosted.window.firstResponder === hosted.window })
        #expect(await staysFalse(for: .milliseconds(100)) { hosted.window.firstResponder !== hosted.window })
        await hosted.close()
    }

    @Test func aSheetRefusesTheFocusCommands() async {
        let hosted = await hosted()
        var beeps = 0
        var actions = SceneActions(scene: hosted.scene, store: hosted.app.store)
        actions.beep = { beeps += 1 }
        let sheet = TestWindow(size: NSSize(width: 100, height: 100))
        hosted.window.beginSheet(sheet) { _ in }
        #expect(await F.eventually { hosted.window.attachedSheet != nil })
        actions.focusRegion(.right)
        #expect(beeps == 1 && hosted.focused == .main)
        hosted.window.endSheet(sheet)
        await hosted.close()
    }

    /// The side hidden with its tab remembered, then focus taken in main: showing the side again doesn't tint it.
    @Test func enteringMainForgetsAHiddenRegionsTab() {
        let scene = SceneModel()
        var session = Self.session()
        scene.setFocus(.files, in: session)
        session.layout?.sideCollapsed = true
        scene.focusEntered(.main, in: session)
        session.layout?.sideCollapsed = false
        #expect(scene.focusedRegion(in: session.id, layout: session.effectiveLayout) == .main)
    }

    @Test func hidingTheFocusedRegionLeavesMainFocused() {
        let scene = SceneModel()
        var session = Self.session()
        scene.setFocus(.files, in: session)
        #expect(scene.focusedRegion(in: session.id, layout: session.effectiveLayout) == .side)
        session.layout?.sideCollapsed = true
        #expect(scene.focusedRegion(in: session.id, layout: session.effectiveLayout) == .main)
    }

    /// A tab about to open claimed focus: the keyboard moving inside the region focused meanwhile doesn't take the claim.
    @Test func enteringTheFocusedRegionKeepsAPendingTabsClaim() {
        let scene = SceneModel()
        let session = Self.session()
        let pending = Surface.preview(PreviewTabID(host: W.host, local: "new"))
        scene.willOpen(pending, in: .side, session: session.id)
        scene.focusEntered(.main, in: session)
        #expect(scene.rememberedFocus(in: session.id) == pending)
    }
}
