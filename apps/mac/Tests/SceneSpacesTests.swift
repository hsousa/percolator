import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// #1580: a window's space: showing one with what was last open in it, following the selection and the layout, and what
/// closes when a space or the host goes. The rules themselves: Client `SidebarSpacesTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneSpacesTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let a = ProjectID(host: host, local: "a"), b = ProjectID(host: host, local: "b")
    nonisolated static let home = SpaceID(host: host, local: "home"), work = SpaceID(host: host, local: "work"), play = SpaceID(host: host, local: "play")

    nonisolated static func session(_ local: String, in project: ProjectID) -> Session {
        Session(id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root, status: .idle, agents: [],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }
    nonisolated static let sa = session("sa", in: a), sb = session("sb", in: b)

    /// Home: a; Work: b; Play: empty.
    nonisolated static func layout(_ spaces: [SpaceID] = [home, work, play], b target: SpaceID = work) -> SidebarLayout {
        SidebarLayout(entries: [.project(a), .project(b)], spaces: spaces.map { SidebarSpace(id: $0, name: $0.local) },
                      projectSpaces: [a: home, b: target])
    }

    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation
        private let sent = Mutex<[[SidebarOp]]>([])
        private let refuses: Bool
        var ops: [[SidebarOp]] { sent.withLock { $0 } }

        init(refuses: Bool) {
            self.refuses = refuses
            let projects = [a, b].map { Project(id: $0, name: $0.local, path: "/\($0.local)", isGitRepository: false) }
            welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                              snapshot: Snapshot(projects: projects, sessions: [sa, sb], sidebar: layout()), seq: 0)
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func push(_ layout: SidebarLayout, seq: UInt64 = 1) { sink.yield(SequencedEvent(seq: seq, event: .sidebar(layout))) }

        func request(_ request: Request) async throws -> Response {
            guard case .sidebarApply(let params) = request else { return .accepted }
            sent.withLock { $0.append(params.ops) }
            return refuses ? .failure(ProtocolError(code: .invalidRequest, message: "no")) : .sidebarLayout(.empty)
        }

        func close() async { sink.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    private func connected(refuses: Bool = false) async -> (SceneModel, DaemonStore, Link) {
        let link = Link(refuses: refuses)
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        return (SceneModel(), store, link)
    }

    /// The daemon's new layout, as `RootView`'s follower passes it on.
    private func change(_ layout: SidebarLayout, _ scene: SceneModel, _ store: DaemonStore, _ link: Link) async {
        let old = store.sidebar
        link.push(layout)
        #expect(await HostScopeFixtures.eventually { store.sidebar == layout })
        scene.spacesChanged(in: store, was: old)
    }

    @Test func showingASpaceBringsBackWhatWasOpenInIt() async {
        let (scene, store, _) = await connected()
        #expect(scene.shownSpace(in: store.sidebar) == Self.home)
        scene.selection = .session(Self.sb.id)
        scene.showSpaceOfSelection(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work)
        scene.selection = .project(Self.a)
        scene.showSpaceOfSelection(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home)
        scene.editingProject = Self.a
        scene.showSpace(Self.work, in: store)
        #expect(scene.selection == .session(Self.sb.id))
        #expect(scene.editingProject == nil, "its header is out of sight, not gone: the popover would stay")
        scene.showSpace(Self.play, in: store)
        #expect(scene.selection == nil)
        scene.showSpace(Self.home, in: store)
        #expect(scene.selection == .project(Self.a))
        await store.stop()
    }

    /// #1581: ⌃1–9 by position, a swipe or a mouse button one on and no further than the ends.
    @Test func keysAndGesturesShowSpacesByPosition() async {
        let (scene, store, link) = await connected()
        let actions = SceneActions(scene: scene, store: store)
        #expect(actions.commandContext.spaceNames == ["home", "work", "play"])
        var offline = actions
        offline.listsSpaces = false
        #expect(offline.commandContext.spaceNames.isEmpty, "the host's state is in the list's place")
        actions.switchToSpace(at: 2)
        #expect(scene.shownSpace(in: store.sidebar) == Self.play)
        actions.switchToSpace(at: 3)
        scene.showAdjacentSpace(1, in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.play, "past the end")
        scene.showAdjacentSpace(-1, in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work)
        // One space left: the commands go.
        await change(Self.layout([Self.home], b: Self.home), scene, store, link)
        #expect(actions.commandContext.spaceNames.isEmpty)
        await store.stop()
    }

    /// #1581: a swipe's space shows when its slide lands; what the person does meanwhile wins.
    @Test func aSwipesSpaceShowsWhenItLandsUnlessAnotherSwitchCameFirst() async {
        let (scene, store, link) = await connected()
        scene.landingSpace = Self.work
        #expect(scene.shownSpace(in: store.sidebar) == Self.home)
        scene.landSpace(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work && scene.landingSpace == nil)

        // ⌃2, the space it still shows: back to it.
        scene.landingSpace = Self.play
        scene.showSpace(Self.work, in: store)
        scene.landSpace(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work)
        // A mouse button goes on from where the swipe lands; at the end it lands at once.
        scene.landingSpace = Self.home
        scene.showAdjacentSpace(1, in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work && scene.landingSpace == nil)
        scene.landingSpace = Self.play
        scene.showAdjacentSpace(1, in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.play && scene.landingSpace == nil)
        // An opened session.
        scene.landingSpace = Self.work
        scene.selection = .session(Self.sa.id)
        scene.showSpaceOfSelection(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home && scene.landingSpace == nil)
        // Its space is deleted, or the window shows another host.
        scene.landingSpace = Self.play
        await change(Self.layout([Self.home, Self.work]), scene, store, link)
        #expect(scene.landingSpace == nil)
        scene.landingSpace = Self.work
        scene.selectHost(.remote("studio"))
        #expect(scene.landingSpace == nil)
        await store.stop()
    }

    /// Back, and an opened session (a link, a notification, a palette row), show the session's space; ⇧⌘] stays in it.
    @Test func navigationShowsTheSessionsSpaceAndCyclingStaysInIt() async {
        let (scene, store, _) = await connected()
        scene.selectedSessionID = Self.sa.id
        scene.showSpaceOfSelection(in: store)
        scene.show(HostSession(host: .local, session: Self.sb.id))
        scene.showSpaceOfSelection(in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work)
        #expect(SceneActions(scene: scene, store: store).currentProject == Self.b)
        scene.goBack { store.isLive($0) }
        scene.showSpaceOfSelection(in: store)
        #expect(scene.selectedSessionID == Self.sa.id)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home)

        let model = SidebarModel(projects: store.projects, sessions: store.sidebarSessions, layout: store.sidebar, space: scene.shownSpace(in: store.sidebar))
        scene.setSessionOrder(model.sessionOrder)
        scene.cycleSession(1)
        #expect(scene.selectedSessionID == Self.sa.id, "the other space's session is not next")
        await store.stop()
    }

    @Test func theWindowFollowsItsMovedProjectAndADeletedSpace() async {
        let (scene, store, link) = await connected()
        scene.selection = .session(Self.sb.id)
        scene.showSpaceOfSelection(in: store)
        await change(Self.layout(b: Self.play), scene, store, link)
        #expect(scene.shownSpace(in: store.sidebar) == Self.play)
        #expect(scene.selection == .session(Self.sb.id))
        await store.stop()

        // Deleted by another client with nothing selected: to where its project went.
        let (other, otherStore, otherLink) = await connected()
        other.showSpace(Self.work, in: otherStore)
        await change(Self.layout([Self.home, Self.play], b: Self.play), other, otherStore, otherLink)
        #expect(other.shownSpace(in: otherStore.sidebar) == Self.play)
        await otherStore.stop()
    }

    @Test func aNewProjectGoesToItsGroupsSpaceElseTheShownOne() async {
        let (scene, store, link) = await connected()
        let group = GroupID(host: Self.host, local: "g")
        var layout = Self.layout()
        layout.entries.append(.group(SidebarGroup(id: group, name: "G", projectIDs: [], space: Self.play)))
        await change(layout, scene, store, link)
        scene.showSpace(Self.work, in: store)
        #expect(scene.spaceForNewProject(in: nil, store: store) == Self.work)
        #expect(scene.spaceForNewProject(in: group, store: store) == Self.play)
        #expect(scene.spaceForNewProject(in: GroupID(host: Self.host, local: "gone"), store: store) == Self.work)
        // Add Project's footer follows a space shown behind it.
        nonisolated(unsafe) var redrawn = false
        _ = withObservationTracking { scene.spaceForNewProject(in: nil, store: store) } onChange: { redrawn = true }
        scene.showSpace(Self.play, in: store)
        #expect(redrawn)
        await store.stop()
    }

    @Test func aCreatedSpaceShowsOnceTheMirrorHasIt() async {
        let (scene, store, link) = await connected()
        let new = SpaceID(host: Self.host, local: "new")
        scene.showSpace(new, in: store)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home)
        await change(Self.layout([Self.home, Self.work, Self.play, new]), scene, store, link)
        #expect(scene.shownSpace(in: store.sidebar) == new)
        #expect(scene.awaitedSpace == nil)
        await store.stop()
    }

    @Test func theSheetsCloseWithTheirSpaceAndWithTheHost() async {
        let (scene, store, link) = await connected()
        scene.spaceForm = SpaceFormRequest(mode: .edit(SidebarSpace(id: Self.work, name: "work")))
        #expect(scene.sheet(pairing: false) == .spaceForm)
        #expect(scene.hasOtherPresentation && !scene.canPresentPairing(showingPairing: false))
        scene.requestRemoveSpace(Self.work, in: store)
        #expect(scene.removingSpace == Self.work)
        await change(Self.layout([Self.home, Self.play], b: Self.home), scene, store, link)
        #expect(scene.spaceForm == nil && scene.removingSpace == nil && scene.sheet(pairing: false) == nil)

        scene.spaceForm = SpaceFormRequest(mode: .create)
        scene.requestRemoveSpace(Self.home, in: store)
        #expect(scene.sheet(pairing: false) == .spaceForm)
        scene.selectHost(.remote("studio"))
        #expect(scene.spaceForm == nil && scene.removingSpace == nil)
        await store.stop()
    }

    @Test func anEmptySpaceGoesWithoutAQuestion() async {
        let (scene, store, link) = await connected()
        scene.requestRemoveSpace(Self.play, in: store)
        #expect(scene.removingSpace == nil)
        #expect(await HostScopeFixtures.eventually { link.ops == [[.deleteSpace(Self.play, into: Self.work)]] })
        await store.stop()
    }

    @Test func aRefusedRemovalShowsInTheAlert() async throws {
        let (scene, store, _) = await connected(refuses: true)
        scene.requestRemoveSpace(Self.work, in: store)
        let confirmation = try #require(RemoveSpaceConfirmation(space: Self.work, store: store))
        await scene.removeSpace(confirmation, choice: .move(into: Self.home), in: store)
        #expect(scene.removingSpace == nil)
        #expect(scene.errorMessage == ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "no")))
        await store.stop()
    }
}
