import CoreTransferable
import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct TabMoveActionTests {
    static let host = HostID(rawValue: "h")
    static let terminal = TerminalID(host: host, local: "t1")
    static let projectID = ProjectID(host: host, local: "p")

    /// A session with Diff and Files in main, a terminal in the (open) bottom, nothing in the collapsed side.
    static var session: Session {
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: projectID, name: "main",
            workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        session.layout = SessionLayout(main: [.diff, .files], bottom: [.terminal(terminal)], side: [], sideCollapsed: true)
        return session
    }

    /// The same session as its project's home, with the pinned Home tab first in main.
    static var home: Session {
        var session = Self.session
        session.layout?.main.insert(.home, at: 0)
        return session
    }

    static func project(home: SessionID?) -> Project {
        Project(id: projectID, name: "demo", path: "/tmp/demo", isGitRepository: true, homeSessionID: home)
    }

    /// A daemon holding `session`: records each `layout.apply` batch and answers with the layout after it (moves and
    /// collapse flags applied as the daemon would, kept for the next batch), or throws `failure`.
    private final class MoveLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let session: Mutex<Session>
        private let failure: ProtocolError?
        private let sent = Mutex<[[LayoutOp]]>([])
        var applied: [[LayoutOp]] { sent.withLock { $0 } }
        private let closedTerminals = Mutex<[TerminalID]>([])
        /// Every `terminal.close` sent, in order.
        var terminalCloses: [TerminalID] { closedTerminals.withLock { $0 } }

        init(session: Session, project: Project, failure: ProtocolError? = nil) {
            self.session = Mutex(session)
            self.failure = failure
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [project], sessions: [session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            if case .terminalClose(let target) = request {
                closedTerminals.withLock { $0.append(target.terminalID) }
                session.withLock { current in
                    current = Self.applying([.closeTab(.terminal(target.terminalID))], to: current)
                }
                return .accepted
            }
            guard case .layoutApply(let params) = request else { return .accepted }
            sent.withLock { $0.append(params.ops) }
            if let failure { throw failure }
            let updated = session.withLock { current in
                current = Self.applying(params.ops, to: current)
                return current
            }
            return .session(updated)
        }

        static func applying(_ ops: [LayoutOp], to session: Session) -> Session {
            var layout = session.effectiveLayout
            for operation in ops {
                switch operation {
                case .moveTab(let surface, let region, let index):
                    layout.main.removeAll { $0 == surface }
                    layout.bottom.removeAll { $0 == surface }
                    layout.side.removeAll { $0 == surface }
                    var list = layout.surfaces(in: region)
                    list.insert(surface, at: min(index ?? list.count, list.count))
                    switch region {
                    case .main: layout.main = list
                    case .bottom: layout.bottom = list
                    case .side: layout.side = list
                    }
                case .closeTab(let surface):
                    layout.main.removeAll { $0 == surface }
                    layout.bottom.removeAll { $0 == surface }
                    layout.side.removeAll { $0 == surface }
                case .setCollapsed(.bottom, let collapsed): layout.bottomCollapsed = collapsed
                case .setCollapsed(.side, let collapsed): layout.sideCollapsed = collapsed
                default: break
                }
            }
            var updated = session
            updated.layout = layout
            return updated
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: MoveLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @Test func movingSendsOneBatchOfTheTabMoveOpsAndSelectsTheTabInTheTargetRegion() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).moveTab(.files, to: .bottom, before: .terminal(Self.terminal), in: Self.session)
        let expected = TabMove.ops(moving: .files, to: .bottom, before: .terminal(Self.terminal), in: Self.session.effectiveLayout, pinned: nil)
        #expect(link.applied == [expected])
        #expect(expected == [.moveTab(.files, to: .bottom, at: 0)])
        let moved = MoveLink.applying(expected, to: Self.session)
        #expect(scene.state.selection(in: moved).bottom == .files)
        #expect(scene.focusedSurface(in: moved) == .files)
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func movingIntoACollapsedRegionOpensItInTheSameBatch() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).moveTab(.diff, to: .side, before: nil, in: Self.session)
        #expect(link.applied == [[.moveTab(.diff, to: .side, at: 0), .setCollapsed(.side, false)]])
        let moved = MoveLink.applying(link.applied[0], to: Self.session)
        #expect(scene.state.selection(in: moved).side == .diff)
        await store.stop()
    }

    /// The context menu's Move to Main (`moveTab(before: nil)`) of the bottom's only tab closes the bottom in the
    /// same batch.
    @Test func movingTheLastBottomTabOutClosesTheBottomInTheSameBatch() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).moveTab(.terminal(Self.terminal), to: .main, before: nil, in: Self.session)
        #expect(link.applied == [[.moveTab(.terminal(Self.terminal), to: .main, at: 2), .setCollapsed(.bottom, true)]])
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    // MARK: Close

    /// The side's only tab closes and collapses the side in one batch; a tab with siblings only closes.
    @Test func closingTheLastSideTabCollapsesTheSideInOneBatch() async {
        var session = Self.session
        session.layout = SessionLayout(main: [.diff], bottom: [.terminal(Self.terminal)], side: [.files], sideCollapsed: false)
        let link = MoveLink(session: session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let actions = WorkspaceActions(store: store, scene: SceneModel())
        await actions.close(.files, in: session)
        #expect(link.applied == [[.closeTab(.files), .setCollapsed(.side, true)]])
        // Not in the layout (already closed): nothing sent.
        await actions.close(.settings, in: session)
        #expect(link.applied.count == 1)
        await store.stop()
    }

    @Test func closingATabWithSiblingsOnlyClosesIt() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        await WorkspaceActions(store: store, scene: SceneModel()).close(.files, in: Self.session)
        #expect(link.applied == [[.closeTab(.files)]])
        await store.stop()
    }

    /// A terminal closes through `terminal.close`; the bottom it emptied collapses right after.
    @Test func closingTheLastBottomTerminalCollapsesTheBottomAfterItCloses() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        await WorkspaceActions(store: store, scene: SceneModel()).close(.terminal(Self.terminal), in: Self.session)
        #expect(link.terminalCloses == [Self.terminal])
        #expect(link.applied == [[.setCollapsed(.bottom, true)]])
        await store.stop()
    }

    @Test func aRefusedMoveShowsTheErrorAndSelectsNothing() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil), failure: ProtocolError(code: .notFound, message: "gone"))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        scene.select(.diff, in: Self.session)
        await WorkspaceActions(store: store, scene: scene).moveTab(.files, to: .bottom, before: nil, in: Self.session)
        #expect(link.applied.count == 1)
        #expect(scene.errorMessage != nil)
        #expect(scene.state.selection(in: Self.session).main == .diff)
        #expect(scene.focusedSurface(in: Self.session) == .diff)
        await store.stop()
    }

    /// Two moves of one drop: the second is planned against the layout after the first (side open, Files in it), not
    /// the drop's copy (side collapsed and empty), so it neither reopens the side nor lands before Files.
    @Test func aDropsSecondMoveIsPlannedAgainstTheLayoutAfterTheFirst() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let moves = [
            TabDropMove(surface: .files, region: .side, before: nil),
            TabDropMove(surface: .diff, region: .side, before: nil)
        ]
        await WorkspaceActions(store: store, scene: scene).perform(moves, in: Self.session)
        #expect(link.applied == [
            [.moveTab(.files, to: .side, at: 0), .setCollapsed(.side, false)],
            [.moveTab(.diff, to: .side, at: 1)]
        ])
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func thePinnedHomeNeverMovesAndNothingIsSent() async {
        let link = MoveLink(session: Self.home, project: Self.project(home: Self.home.id))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        await actions.moveTab(.home, to: .bottom, before: nil, in: Self.home)
        // A no-op move (already last in its region) sends nothing either.
        await actions.moveTab(.files, to: .main, before: nil, in: Self.home)
        #expect(link.applied.isEmpty)
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    /// A moved browser tab keeps this window's page (web view, history: keyed by tab, not region), and a moved agent
    /// tab its composer draft (keyed by agent).
    @Test func aMovedBrowserTabKeepsItsPageAndAMovedAgentItsDraft() async {
        let browser = BrowserTabID(host: Self.host, local: "b")
        let agent = AgentID(host: Self.host, local: "a")
        let session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: Self.projectID, name: "main", workspace: .root,
            status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: SessionLayout(main: [.agent(agent), .browser(browser)], sideCollapsed: true),
            browserTabs: [BrowserTab(id: browser, url: "")]
        )
        let link = MoveLink(session: session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let page = scene.browserPage(for: browser) {
            BrowserPage(tabID: browser, dataStore: .nonPersistent(), report: { _ in }, visited: { _, _ in }, openExternally: { _ in })
        }
        scene.setDraft("half a thought", for: agent)
        let actions = WorkspaceActions(store: store, scene: scene)
        await actions.moveTab(.browser(browser), to: .side, before: nil, in: session)
        await actions.moveTab(.agent(agent), to: .bottom, before: nil, in: session)
        #expect(link.applied.count == 2)
        let moved = MoveLink.applying(link.applied.flatMap(\.self), to: session)
        // What RootView keeps after the layout change: the host's browser tabs, whatever region they are in.
        scene.keepBrowserPages(Set((moved.browserTabs ?? []).map(\.id)))
        #expect(scene.existingBrowserPage(browser) === page)
        #expect(scene.browserPage(for: browser) { Issue.record("page recreated"); return page } === page)
        #expect(scene.state.draft(for: agent) == "half a thought")
        await store.stop()
    }

    // MARK: Transferable

    @Test(arguments: [
        Surface.diff, .files, .home, .terminal(TerminalID(host: HostID(rawValue: "h"), local: "t1")),
        .agent(AgentID(host: HostID(rawValue: "h"), local: "a")),
        .unknown(kind: "simulator", id: "sim-1", extra: ["device": .string("iPhone")])
    ])
    func aTabSurvivesTheDragPasteboardWithItsSession(_ surface: Surface) async throws {
        let payload = TabDragPayload(session: Self.session.id, surface: surface)
        let data = try await payload.exported(as: .percolatorSurface)
        let decoded = try await TabDragPayload(importing: data, contentType: .percolatorSurface)
        #expect(decoded == payload)
    }

    @Test func theSurfaceTypeIsTheAppsExportedDataType() {
        #expect(UTType.percolatorSurface.identifier == "com.butitworks.percolator.surface")
        #expect(UTType.percolatorSurface.conforms(to: .data))
    }

    // MARK: Drop handling (`TabDrop.drop`, every handler's path)

    static func id(_ surface: Surface, in session: SessionID = session.id) -> TabDragID {
        TabDragID(session: session, surface: surface.id)
    }

    /// Waits until the store has had `count` batches sent (moves run in a task), then a little more for strays.
    private static func settle(_ link: MoveLink, count: Int) async {
        _ = await HostScopeFixtures.eventually { link.applied.count >= count }
    }

    @Test func anotherSessionsSameKindTabDropsNothingOnEveryTarget() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        let foreign = Self.id(.diff, in: SessionID(host: Self.host, local: "other"))
        for target in [TabDropTarget.strip(.bottom), .strip(.main), .body(.bottom), .area(.side), .toggle(.side)] {
            TabDrop.drop([foreign], on: target, before: nil, session: Self.session, scene: scene, actions: actions)
        }
        // A drop of this session's own Diff afterwards still moves (nothing was claimed): one batch, the only one.
        TabDrop.drop([Self.id(.diff)], on: .strip(.bottom), before: nil, session: Self.session, scene: scene, actions: actions)
        await Self.settle(link, count: 1)
        #expect(link.applied == [[.moveTab(.diff, to: .bottom, at: 1)]])
        await store.stop()
    }

    @Test func oneDropReachingEveryHandlerOfItsOwnStripSendsOneBatch() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.beginTabDrag(.files, from: .main)
        let actions = WorkspaceActions(store: store, scene: scene)
        // Reorder closure (before Diff), the strip's drop destination, the workspace row's `.strip(.main)`.
        TabDrop.drop([Self.id(.files)], on: .strip(.main), before: Self.id(.diff), session: Self.session, scene: scene, actions: actions)
        TabDrop.drop([Self.id(.files)], on: .strip(.main), before: Self.id(.diff), session: Self.session, scene: scene, actions: actions)
        TabDrop.drop([Self.id(.files)], on: .strip(.main), before: nil, session: Self.session, scene: scene, actions: actions)
        await Self.settle(link, count: 1)
        #expect(link.applied == [[.moveTab(.files, to: .main, at: 0)]])
        #expect(scene.tabDrag == nil)
        // A quick genuine re-drag of the same tab starts a new drag, which resets the latch: it moves again.
        scene.beginTabDrag(.files, from: .main)
        TabDrop.drop([Self.id(.files)], on: .strip(.bottom), before: nil, session: Self.session, scene: scene, actions: actions)
        await Self.settle(link, count: 2)
        #expect(link.applied.count == 2)
        await store.stop()
    }

    @Test func aDropOnItsOwnRegionsBodySendsNothing() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        TabDrop.drop([Self.id(.files)], on: .body(.main), before: nil, session: Self.session, scene: scene, actions: actions)
        // A later drop elsewhere still goes (the body claimed nothing), and is the only batch.
        TabDrop.drop([Self.id(.files)], on: .body(.bottom), before: nil, session: Self.session, scene: scene, actions: actions)
        await Self.settle(link, count: 1)
        #expect(link.applied == [[.moveTab(.files, to: .bottom, at: 1)]])
        await store.stop()
    }

    @Test func aTabClosedMidDragDropsNothingWhileOneClosedSinceTheLastEventIsRefused() async {
        // The window's layout no longer has Files: nothing is sent.
        var closed = Self.session
        closed.layout?.main.removeAll { $0 == .files }
        let link = MoveLink(session: closed, project: Self.project(home: nil), failure: ProtocolError(code: .notFound, message: "gone"))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        TabDrop.drop([Self.id(.files)], on: .strip(.bottom), before: nil, session: closed, scene: scene, actions: actions)
        // The window still shows Files (its close not mirrored yet): sent, refused `notFound`, shown in the alert.
        TabDrop.drop([Self.id(.files)], on: .strip(.bottom), before: nil, session: Self.session, scene: scene, actions: actions)
        _ = await HostScopeFixtures.eventually { scene.errorMessage != nil }
        #expect(link.applied == [[.moveTab(.files, to: .bottom, at: 1)]])
        #expect(scene.errorMessage != nil)
        await store.stop()
    }

    @Test func aStripSlotFromAnotherRegionResolvesAgainstTheWholeLayout() async {
        let link = MoveLink(session: Self.session, project: Self.project(home: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        // Files dropped before the bottom's terminal: index 0 there.
        TabDrop.drop(
            [Self.id(.files)], on: .strip(.bottom), before: Self.id(.terminal(Self.terminal)), session: Self.session,
            scene: scene, actions: actions
        )
        await Self.settle(link, count: 1)
        #expect(link.applied == [[.moveTab(.files, to: .bottom, at: 0)]])
        await store.stop()
    }

    @Test func leavingTheWorkspaceIsAPointOutsideItsRow() {
        let row = CGRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(TabDropFrames.leavesWorkspace(at: CGPoint(x: 100, y: -4), row: row)) // up into the toolbar
        #expect(TabDropFrames.leavesWorkspace(at: CGPoint(x: 1000, y: 300), row: row))
        #expect(!TabDropFrames.leavesWorkspace(at: CGPoint(x: 100, y: 40), row: row)) // onto main's body
    }

    @Test func leavingTheStripUpwardClearsTheTarget() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.beginTabDrag(.files, from: .main)
        let geometry = TabDropFrames.geometry(
            row: CGRect(x: 0, y: 0, width: 1000, height: 800), column: CGRect(x: 0, y: 0, width: 1000, height: 800),
            bottom: .zero, side: .zero, layout: SessionLayout(main: [.diff, .files], bottomCollapsed: true, sideCollapsed: true)
        )
        scene.moveTabDrag(to: CGPoint(x: 100, y: 10), in: geometry)
        #expect(scene.tabDrag?.target == .strip(.main))
        scene.leaveWorkspaceTabDrag()
        #expect(scene.tabDrag?.target == nil)
        #expect(scene.tabDrag?.pointer == nil)
    }

    @Test func liveFramesBuildTheHitTestGeometry() {
        let row = CGRect(x: 0, y: 0, width: 1000, height: 800)
        var layout = SessionLayout(main: [.diff], bottom: [.files], bottomFraction: 0.25, sideFraction: 0.3, sideCollapsed: true)
        let open = TabDropFrames.geometry(
            row: row, column: row, bottom: CGRect(x: 0, y: 560, width: 1000, height: 240), side: .zero, layout: layout
        )
        #expect(open.main == CGRect(x: 0, y: 0, width: 1000, height: 560))
        #expect(open.bottom == CGRect(x: 0, y: 560, width: 1000, height: 240))
        #expect(open.side == nil)
        let sideWidth = SidePanelWidth.width(fraction: 0.3, total: 1000)
        #expect(open.resultSide == CGRect(x: 1000 - sideWidth, y: 0, width: sideWidth, height: 800))
        #expect(open.stripHeight == TabDropFrames.stripHeight)
        #expect(open.bottomToggle == nil && open.sideToggle == nil)
        // Collapsed bottom: main takes the column, the would-be panel sits at its foot; the stale frame is ignored.
        layout.bottomCollapsed = true
        let closed = TabDropFrames.geometry(
            row: row, column: row, bottom: CGRect(x: 0, y: 560, width: 1000, height: 240), side: .zero, layout: layout
        )
        #expect(closed.main == row)
        #expect(closed.bottom == nil)
        #expect(closed.resultBottom == CGRect(x: 0, y: 600, width: 1000, height: 200))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 790), in: closed) == .area(.bottom))
    }

    // MARK: Drag state

    @Test func endingTheDragClearsIt() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.beginTabDrag(.files, from: .main)
        #expect(scene.tabDrag == TabDragState(surface: .files, sourceRegion: .main))
        scene.hoverTabDrag(.toggle(.side))
        #expect(scene.tabDrag?.target == .toggle(.side))
        scene.endTabDrag()
        #expect(scene.tabDrag == nil)
    }

    @Test func aPayloadRequestAfterTheButtonIsUpStartsNoDrag() {
        let scene = SceneModel()
        scene.mouseIsDown = { false }
        scene.beginTabDrag(.files, from: .main)
        #expect(scene.tabDrag == nil)
    }

    @Test func theWatchdogEndsADragWhoseEndWasMissed() {
        let scene = SceneModel()
        scene.tabDragWatchInterval = .seconds(3600) // ticked by hand below
        final class Button { var down = true }
        let button = Button()
        scene.mouseIsDown = { button.down }
        scene.beginTabDrag(.files, from: .main)
        for _ in 0..<3 { #expect(scene.tickTabDragWatch()) } // still held: still dragging
        button.down = false
        #expect(scene.tickTabDragWatch()) // one released tick could race the drop's own end
        #expect(scene.tabDrag != nil)
        #expect(!scene.tickTabDragWatch())
        #expect(scene.tabDrag == nil)
    }

    @Test func switchingHostEndsTheDrag() {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.beginTabDrag(.files, from: .main)
        scene.selectHost(.remote("studio"))
        #expect(scene.tabDrag == nil)
    }

    @Test func aSecondHandlerOfTheSameDropIsRefused() {
        let scene = SceneModel()
        #expect(scene.claimTabDrop(.files))
        #expect(!scene.claimTabDrop(.files))
    }
}
