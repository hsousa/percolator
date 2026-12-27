import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A workspace's Overview (#1635, ADR 0067): main's first tab in every client, unknown to the daemon.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectOverviewTabTests {
    private static let workspace = SessionID(host: Fixtures.host, local: "s-ws")
    private static let terminal = Surface.terminal(TerminalID(host: Fixtures.host, local: "t"))
    private static let project: Project = {
        var project = Fixtures.project("alpha")
        project.workspaceSessionID = workspace
        return project
    }()

    private static func session(main: [Surface]? = nil, side: [Surface] = []) -> Session {
        var session = Fixtures.session("ws", in: project)
        session.agents = []
        session.layout = main.map { SessionLayout(main: $0, side: side, sideCollapsed: side.isEmpty) }
        return session
    }

    private func connected(_ sessions: [Session], projects: [Project],
                           responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: projects, sessions: sessions), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    // MARK: The mirror

    @Test func aWorkspaceLeadsWithItAndNoOtherSessionHasIt() async {
        let other = Fixtures.session("a", in: Self.project)
        let (store, link) = await connected([Self.session(), other], projects: [Self.project])
        #expect(store.session(Self.workspace)?.effectiveLayout.main == [.overview])
        #expect(store.session(Self.workspace)?.isProjectWorkspace == true)
        #expect(store.session(other.id) == other && !other.isProjectWorkspace)
        link.emit(1, .sessionUpserted(Self.session(main: [.diff, .files])))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.session(Self.workspace)?.effectiveLayout.main == [.overview, .diff, .files])
        await store.stop()
    }

    /// The field and its session may arrive in either order, and a field cleared later takes the tab with it.
    @Test func itFollowsTheProjectsField() async {
        let plain = Fixtures.project("alpha")
        let (store, link) = await connected([Self.session(main: [.diff])], projects: [plain])
        #expect(store.session(Self.workspace)?.effectiveLayout.main == [.diff])
        link.emit(1, .projectUpserted(Self.project))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.session(Self.workspace)?.effectiveLayout.main == [.overview, .diff])
        link.emit(2, .projectUpserted(plain))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.session(Self.workspace)?.effectiveLayout.main == [.diff])
        await store.stop()
    }

    /// A tab of that kind in a stored layout (another build's) is the same one, wherever it was.
    @Test func thereIsOnlyEverOne() {
        let stored = Surface.unknown(kind: "overview", id: "x")
        let shown = SessionLayout(main: [.diff, stored], side: [.overview, .files]).showingOverview()
        #expect(shown.main == [.overview, .diff] && shown.side == [.files])
        #expect(shown.showingOverview() == shown)
    }

    // MARK: Requests

    @Test func indexesInMainAreSentAsTheDaemonCountsThem() {
        let ops: [LayoutOp] = [
            .openTab(.diff, in: .main, at: 1), .openTab(.files, in: .main, at: nil), .moveTab(.diff, to: .main, at: 3),
            .moveTab(.diff, to: .main, at: 0), .moveTab(.diff, to: .side, at: 2), .closeTab(.diff), .setCollapsed(.side, true),
        ]
        #expect(LayoutOp.withoutOverview(ops) == [
            .openTab(.diff, in: .main, at: 0), .openTab(.files, in: .main, at: nil), .moveTab(.diff, to: .main, at: 2),
            .moveTab(.diff, to: .main, at: 0), .moveTab(.diff, to: .side, at: 2), .closeTab(.diff), .setCollapsed(.side, true),
        ])
        #expect(LayoutOp.withoutOverview([.closeTab(.overview), .moveTab(.overview, to: .side, at: 0), .openTab(.overview, in: .main, at: nil)]).isEmpty)
    }

    @Test func theStoreTranslatesAWorkspacesRequestAndItsAnswer() async throws {
        let answered = Self.session(main: [.files, .diff])
        let other = Fixtures.session("a", in: Self.project)
        let (store, link) = await connected([Self.session(main: [.diff, .files]), other], projects: [Self.project]) { _ in .session(answered) }
        let updated = try await store.applyLayout([.moveTab(.files, to: .main, at: 1)], to: Self.workspace)
        #expect(updated.effectiveLayout.main == [.overview, .files, .diff])
        #expect(link.intents.last == .layoutApply(LayoutApplyParams(sessionID: Self.workspace, ops: [.moveTab(.files, to: .main, at: 0)])))
        _ = try await store.applyLayout([.moveTab(.files, to: .main, at: 1)], to: other.id)
        #expect(link.intents.last == .layoutApply(LayoutApplyParams(sessionID: other.id, ops: [.moveTab(.files, to: .main, at: 1)])))
        // Nothing left to ask: no request (the daemon refuses an empty batch).
        let count = link.intents.count
        #expect(try await store.applyLayout(.closeTab(.overview), to: Self.workspace).isProjectWorkspace)
        #expect(link.intents.count == count)
        await store.stop()
    }

    // MARK: Tabs

    @Test func itNeverClosesOrMovesAndNothingGoesBeforeIt() {
        let layout = SessionLayout(main: [.overview, .diff, .files], side: [Self.terminal], sideCollapsed: false)
        #expect(TabClose.ops(closing: .overview, in: layout).isEmpty)
        #expect(TabMoveMenu.items(surface: .overview, in: layout).isEmpty)
        for region in LayoutRegion.allCases { #expect(TabMove.ops(moving: .overview, to: region, before: nil, in: layout).isEmpty) }
        // Dropped on it, a tab lands right after it.
        #expect(TabMove.ops(moving: .files, to: .main, before: .overview, in: layout) == [.moveTab(.files, to: .main, at: 1)])
        #expect(TabMove.ops(moving: .diff, to: .main, before: .overview, in: layout).isEmpty, "there already")
        #expect(TabMove.ops(moving: Self.terminal, to: .main, before: .overview, in: layout).first == .moveTab(Self.terminal, to: .main, at: 1))
        let alone = SessionLayout(main: [.overview], side: [.diff], sideCollapsed: false)
        #expect(TabMove.ops(moving: .diff, to: .main, before: .overview, in: alone).first == .moveTab(.diff, to: .main, at: 1))
    }

    @Test func closingTheLastOtherTabShowsIt() {
        #expect(TabClose.neighbour(of: .diff, in: SessionLayout(main: [.overview, .diff])) == .overview)
        #expect(TabClose.neighbour(of: .diff, in: SessionLayout(main: [.overview, .diff, .files])) == .files)
    }

    // MARK: Window state

    @Test func itIsShownFirstAndAPickSurvivesARelaunch() throws {
        let session = Self.session(main: [.diff]).showingOverview()
        var state = ClientSceneState()
        #expect(state.selection(in: session).main == .overview)
        state.select(.diff, in: session)
        #expect(state.selection(in: session).main == .diff)
        state.select(.overview, in: session)
        state.setFocus(.overview, in: session)
        let restored = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(restored.selection(in: session).main == .overview && restored.focus(in: session) == .overview)
        // A stored tab that is gone: Overview.
        state.select(.diff, in: session)
        #expect(state.selection(in: Self.session().showingOverview()).main == .overview)
    }

    /// A project shows its workspace; one without (an older daemon, a removed project) shows no session's tabs.
    @Test func whatIsOnScreenIsTheSessionOrTheProjectsWorkspace() async {
        let plain = Fixtures.project("beta"), other = Fixtures.session("a", in: Self.project)
        let (store, link) = await connected([Self.session(), other], projects: [Self.project, plain])
        #expect(ClientSceneState(selectedProject: Self.project.id).sessionIDOnScreen(in: store) == Self.workspace)
        #expect(ClientSceneState(selectedSession: other.id).sessionIDOnScreen(in: store) == other.id)
        #expect(ClientSceneState(selectedProject: plain.id).sessionIDOnScreen(in: store) == nil)
        #expect(ClientSceneState().sessionIDOnScreen(in: store) == nil)
        link.emit(1, .projectRemoved(ProjectRemoved(projectID: Self.project.id)))
        await waitUntil { store.lastSeq == 1 }
        #expect(ClientSceneState(selectedProject: Self.project.id).sessionIDOnScreen(in: store) == nil)
        await store.stop()
    }

    /// A notification or link names the workspace's session: the project is selected at once, with one visit.
    @Test func showingAWorkspaceSelectsItsProject() async {
        let other = Fixtures.session("a", in: Self.project)
        let (store, _) = await connected([Self.session(), other], projects: [Self.project])
        var state = ClientSceneState()
        state.show(other.id, in: store)
        #expect(state.selection == .session(other.id))
        state.show(Self.workspace, in: store)
        #expect(state.selection == .project(Self.project.id))
        #expect(state.history.entries == [.session(other.id), .project(Self.project.id)])
        #expect(state.reconciled(withProjects: [Self.project]) == state)
        await store.stop()
    }

    /// The window selects the project; the workspace's tabs are what it shows.
    @Test func aRevealReachesTheShownProjectsWorkspace() {
        let session = Self.session(main: [.diff]).showingOverview()
        let reveal = LayoutRevealParams(sessionID: session.id, surface: .diff)
        var state = ClientSceneState(selectedProject: Self.project.id)
        #expect(state.shows(session))
        #expect(state.reveal(reveal, on: .local, session: session) && state.selection(in: session).main == .diff)
        var elsewhere = ClientSceneState(selectedProject: Fixtures.project("beta").id)
        #expect(!elsewhere.shows(session) && !elsewhere.reveal(reveal, on: .local, session: session))
        // Another session of the shown project isn't shown.
        #expect(!state.shows(Fixtures.session("a", in: Self.project)))
        #expect(ClientSceneState(selectedSession: session.id).shows(session))
    }
}
