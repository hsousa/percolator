import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A project's workspace in the shared client model (#1634, ADR 0067): never a session row or a live one, always its
/// project's own state.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectWorkspaceModelTests {
    private static let workspace = SessionID(host: Fixtures.host, local: "s-ws")
    private static let project = opened(Fixtures.project("alpha"))
    private static let other = Fixtures.project("beta")
    private static let page = SceneSelection.project(project.id)

    private static func opened(_ project: Project) -> Project {
        var project = project
        project.workspaceSessionID = workspace
        return project
    }

    private static func workspaceSession(_ status: SessionStatus = .idle) -> Session {
        var session = Fixtures.session("ws", in: project, status: status, created: 5)
        session.name = project.name
        if status == .waiting { session.agents[0].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash") }
        return session
    }

    private static func child(_ name: String, in project: Project, of parent: SessionID) -> Session {
        var session = Fixtures.session(name, in: project)
        session.parentID = parent
        return session
    }

    private static func section(_ sessions: [Session], _ id: ProjectID = project.id, projects: [Project] = [project, other]) throws -> SidebarModel.ProjectSection {
        try #require(SidebarModel(projects: projects, sessions: sessions).sections.first { $0.id == id })
    }

    // MARK: Sidebar

    @Test func theProjectsLineCarriesItAndNoRowOrShortcutDoes() throws {
        let sessions = [Self.workspaceSession(.running), Fixtures.session("a", in: Self.project)]
        let model = SidebarModel(projects: [Self.project], sessions: sessions)
        let section = try #require(model.sections.first)
        #expect(section.rows.map(\.name) == ["a"])
        #expect(section.workspace?.id == Self.workspace && section.workspace?.glyph == .working)
        #expect(section.rollup.count == 1)
        #expect(section.rows.first?.sharedWorkspace == false, "the only session row in the folder")
        #expect(model.sessionOrder.map(\.name) == ["a"] && model.quickSwitch.count == 1)
        #expect(model.runningCount == 0)
        #expect(try Self.section(sessions, Self.other.id).workspace == nil)
    }

    @Test func beforeItsFirstOpeningOrOnAnOlderDaemonThereIsNone() throws {
        let sessions = [Fixtures.session("ws", in: Self.project)]
        let section = try Self.section(sessions, projects: [Fixtures.project("alpha")])
        #expect(section.workspace == nil && section.rows.count == 1)
    }

    @Test func itCountsWhileItNeedsThePerson() throws {
        let group = SidebarGroup(id: GroupID(host: Fixtures.host, local: "g"), name: "Work", projectIDs: [Self.project.id])
        let model = SidebarModel(projects: [Self.project], sessions: [Self.workspaceSession(.waiting)], layout: SidebarLayout(entries: [.group(group)]))
        #expect(model.waitingCount == 1)
        guard case .group(let header)? = model.items.first else { Issue.record("no group"); return }
        #expect(header.attentionCount == 1)
        // The menu bar lists what it counts, under the project's name alone.
        let section = try #require(model.sections.first)
        let row = try #require(section.rows(with: .waiting).first)
        #expect(section.attentionLabel(for: row) == "alpha" && section.attentionParts(for: row).session == nil)
        #expect(section.rows(with: .running).isEmpty)
    }

    /// Its agent's sessions are ordinary ones, in its project or another.
    @Test func aSessionItsAgentStartedIsAPlainTopLevelRow() throws {
        let sessions = [Self.workspaceSession(), Self.child("a", in: Self.project, of: Self.workspace), Self.child("b", in: Self.other, of: Self.workspace)]
        for id in [Self.project.id, Self.other.id] {
            let row = try #require(try Self.section(sessions, id).rows.first)
            #expect(!row.isNested && row.crossProjectParent == nil)
            #expect(row.parentName == "alpha", "Detach names it")
            #expect(row.parentID == Self.workspace)
        }
    }

    @Test func aSearchKeepsItsState() throws {
        let model = SidebarModel(projects: [Self.project], sessions: [Self.workspaceSession(), Fixtures.session("find", in: Self.project)])
        guard case .project(let section)? = model.items(matching: "find", branch: { _ in nil }).first else { Issue.record("no project"); return }
        #expect(section.workspace?.id == Self.workspace)
    }

    // MARK: Selection

    @Test func selectingItSelectsItsProjectWithoutASecondVisit() {
        var state = ClientSceneState()
        let a = SessionID(host: Fixtures.host, local: "s-a")
        state.selection = .session(a)
        state.selection = Self.page
        state.selection = .session(Self.workspace)
        state = state.reconciled(withProjects: [Self.project])
        #expect(state.selection == Self.page && state.selectedSession == nil)
        #expect(state.history.entries == [.session(a), Self.page] && state.history.current == Self.page)
        let again = state.reconciled(withProjects: [Self.project])
        #expect(again == state)
    }

    @Test func aVisitedOneBecomesItsProjectAndTheShownEntryStays() {
        var state = ClientSceneState()
        let a = SessionID(host: Fixtures.host, local: "s-a")
        for id in [Self.workspace, a] { state.selection = .session(id) }
        state.spaceSelections = ["local\nh:x": .session(Self.workspace), "remote\nh:x": .session(Self.workspace)]
        state = state.reconciled(withProjects: [Self.project])
        #expect(state.selection == .session(a))
        #expect(state.history.entries == [Self.page, .session(a)] && state.history.cursor == 1)
        #expect(state.spaceSelections == ["local\nh:x": Self.page, "remote\nh:x": .session(Self.workspace)], "another host's ids are its own")
    }

    // MARK: Project page

    private static func page(_ sessions: [Session], workspace: Session?) -> ProjectPageModel {
        ProjectPageModel(project: project, sessions: sessions, accounts: [], globalDefaults: [:], workspace: workspace, providerName: \.rawValue)
    }

    @Test func thePageCountsItOnlyWhileItNeedsThePersonAndListsItsClosedChats() {
        var session = Self.workspaceSession(.waiting)
        session.closedAgents = ["one", "two"].map { name in
            var agent = Agent(id: AgentID(host: Fixtures.host, local: name), conversationID: nil, previousConversationIDs: [], provider: .codex)
            agent.name = name
            return agent
        }
        let page = Self.page([session, Fixtures.session("a", in: Self.project)], workspace: session)
        #expect(page.liveCount == 1 && page.needsYouCount == 1)
        #expect(page.closedChats.map(\.name) == ["two", "one"], "last closed first")
        #expect(page.closedChats.allSatisfy { $0.provider == .codex } && page.history.isEmpty)
        #expect(Self.page([], workspace: nil).closedChats.isEmpty)
    }

    // MARK: Store

    private func connected(_ sessions: [Session], projects: [Project], version: Int = ProtocolVersion.current,
                           responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        var welcome = Fixtures.welcome(projects: projects, sessions: sessions)
        welcome.protocolVersion = version
        let link = ScriptedLink(welcome: welcome, responder: responder), connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func theStoresLiveCountsLeaveItOutAndTheNeedsYouOnesDont() async {
        let running = Fixtures.session("a", in: Self.project, status: .running)
        let (store, link) = await connected([Self.workspaceSession(.running), running], projects: [Self.project])
        #expect(store.attention == AttentionCounts(running: 1, waiting: 0) && store.liveSessionCount == 1)
        link.emit(1, .sessionUpserted(Self.workspaceSession(.waiting)))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.attention == AttentionCounts(running: 1, waiting: 1) && store.liveSessionCount == 1 && store.needsYouCount == 1)
        #expect(store.workspace(of: Self.project.id)?.id == Self.workspace)
        #expect(store.workspaceProject(of: Self.workspace) == Self.project.id && store.workspaceProject(of: running.id) == nil)
        await store.stop()
    }

    /// The field may move under sessions the store holds already: the counts follow.
    @Test func theCountsFollowAProjectGainingOrLosingItsWorkspace() async {
        let plain = Fixtures.project("alpha")
        let (store, link) = await connected([Self.workspaceSession(.running)], projects: [plain])
        #expect(store.attention.running == 1 && store.liveSessionCount == 1)
        link.emit(1, .projectUpserted(Self.project))
        await waitUntil { store.lastSeq == 1 }
        #expect(store.attention.running == 0 && store.liveSessionCount == 0)
        link.emit(2, .projectUpserted(plain))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.attention.running == 1 && store.liveSessionCount == 1)
        link.emit(3, .projectUpserted(Self.project))
        link.emit(4, .projectRemoved(ProjectRemoved(projectID: plain.id)))
        await waitUntil { store.lastSeq == 4 }
        #expect(store.attention == AttentionCounts() && store.liveSessionCount == 0)
        await store.stop()
    }

    @Test func openingAsksTheDaemonAndTheEventsBringIt() async throws {
        let session = Self.workspaceSession()
        let (store, link) = await connected([], projects: [Fixtures.project("alpha")]) { _ in .session(session) }
        #expect(store.supportsProjectWorkspaces)
        #expect(try await store.openProjectWorkspace(Self.project.id).id == Self.workspace)
        #expect(link.intents.contains(.projectOpenWorkspace(ProjectTarget(projectID: Self.project.id))))
        #expect(store.workspace(of: Self.project.id) == nil, "the mirror moves by events only")
        await store.stop()
    }

    @Test func anUnexpectedAnswerThrows() async {
        let (store, _) = await connected([], projects: [Self.project])
        await #expect(throws: ClientError.self) { try await store.openProjectWorkspace(Self.project.id) }
        await store.stop()
    }

    @Test func anOlderDaemonHasNone() async {
        let (store, _) = await connected([], projects: [Self.other], version: ProtocolVersion.projectWorkspaces - 1)
        #expect(!store.supportsProjectWorkspaces && store.workspace(of: Self.other.id) == nil)
        await store.stop()
    }
}
