import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1634 (ADR 0067): each project has one workspace, a `.root` session `Project.workspaceSessionID` names.
@Suite(.timeLimit(.minutes(1))) struct ProjectWorkspaceTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let workspace: Session
    }

    private func rig(recordTurns: Bool = false) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: recordTurns)
        let project = try await f.manager.addProject(path: f.repo.path)
        let workspace = try await f.manager.openProjectWorkspace(project.id)
        return Rig(f: f, project: project, workspace: workspace)
    }

    /// A project without a workspace: from before #1635, or one whose save failed.
    private func bare(_ f: ManagerFixture) async throws -> Project {
        try await f.store.addProject(at: f.repo.path) {
            Project(id: ProjectID(host: ManagerFixture.host), name: "snout", path: f.repo.path, isGitRepository: true)
        }
    }

    private func reloaded(_ f: ManagerFixture) async throws -> StateStore {
        await f.store.flush()
        let store = StateStore(paths: f.paths, hub: EventHub())
        _ = try await store.load()
        return store
    }

    private func refusal(_ body: () async throws -> some Any) async -> ProtocolError? {
        do { _ = try await body(); return nil } catch { return error as? ProtocolError }
    }

    // MARK: Every project has one

    @Test func addingAProjectMakesItsWorkspaceOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let id = try #require(project.workspaceSessionID)
        #expect(await f.store.session(id)?.name == project.name)
        #expect(try await f.manager.addProject(path: f.repo.path).workspaceSessionID == id)
        #expect(await f.store.sessions(in: project.id).map(\.id) == [id])
    }

    /// A project from before #1635, or one whose workspace is gone.
    @Test func startupGivesProjectsWithoutOneAWorkspaceAndAdoptsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bare(f)
        let root = try await f.rootSession(in: project.id, named: "mine")
        await f.manager.ensureProjectWorkspaces()
        let id = try #require(await f.store.project(project.id)?.workspaceSessionID)
        #expect(id != root.id)
        #expect(await f.store.session(root.id)?.name == "mine")
        await f.manager.ensureProjectWorkspaces()
        #expect(await f.store.sessions(in: project.id).count == 2)
    }

    /// The build that can read the row finds its workspace again: startup must not replace it.
    @Test func startupLeavesAnUnreadableWorkspaceAlone() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.store.flush()
        try StateRows.editSession(rig.f.paths, rig.workspace.id) { $0["status"] = 7 }
        let store = try await reloaded(rig.f)
        #expect(await store.projectsWithoutWorkspace().isEmpty)
    }

    @Test func aProjectIsAddedEvenWhenItsWorkspaceCantBeSaved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try StateRows.failWrites(f.paths, of: "session")
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.workspaceSessionID == nil)
        try StateRows.allowWrites(f.paths, of: "session")
        await f.manager.ensureProjectWorkspaces()
        #expect(await f.store.project(project.id)?.workspaceSessionID != nil)
    }

    /// The hook can take 5 s a project (`SimulatorServicesSync.prepare`).
    @Test func neitherStartupNorAddWaitsForTheCheckoutToBeReady() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (released, release) = AsyncStream<Void>.makeStream()
        let ready = Mutex<[SessionID]>([])
        await f.manager.setCheckoutReady { session, _ in
            for await _ in released { break }
            ready.withLock { $0.append(session.id) }
        }
        _ = try await bare(f)
        await f.manager.ensureProjectWorkspaces()
        let id = try #require(await f.store.projects.first?.workspaceSessionID)
        #expect(ready.withLock { $0 }.isEmpty)
        release.finish()
        #expect(await waitFor { ready.withLock { $0 } == [id] })
    }

    @Test func anUnusedWorkspaceOwnsNoSimulatorOfTheProjectFolder() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let store = rig.f.store
        let project = try #require(await store.project(rig.project.id))
        let folder = CheckoutEnvironment.checkout(session: rig.workspace, project: project).worktree
        func owner(_ sessions: [Session]) -> (project: String, session: String?)? {
            RequestHandler.checkoutOwners(of: [folder], projects: [project], sessions: sessions)[folder]
        }
        #expect(owner([rig.workspace])?.project == project.name)
        #expect(owner([rig.workspace])?.session == nil)
        let root = try await rig.f.rootSession(in: project.id, named: "mine")
        #expect(owner([rig.workspace, root])?.session == "mine")
        #expect(owner([root, rig.workspace])?.session == "mine")
        var second = root
        second.name = "other"
        #expect(owner([root, second])?.session == nil)
    }

    // MARK: Open

    @Test func openingMakesARootSessionWithoutAnAgentOnce() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        #expect(rig.workspace.workspace == .root && rig.workspace.status == .idle)
        #expect(rig.workspace.agents.isEmpty && rig.workspace.name == rig.project.name)
        #expect(rig.workspace.effectiveLayout.main.isEmpty)
        #expect(rig.workspace.startHead == nil, "its Session diff is the uncommitted work")
        #expect(await rig.f.store.project(rig.project.id)?.workspaceSessionID == rig.workspace.id)
        #expect(try await rig.f.manager.openProjectWorkspace(rig.project.id) == rig.workspace)
        #expect(await rig.f.store.sessions(in: rig.project.id).map(\.id) == [rig.workspace.id])
    }

    @Test func concurrentOpensGetTheSameSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bare(f)
        let ids = try await withThrowingTaskGroup(of: SessionID.self) { group in
            for _ in 0 ..< 8 { group.addTask { try await f.manager.openProjectWorkspace(project.id).id } }
            return try await group.reduce(into: Set<SessionID>()) { $0.insert($1) }
        }
        #expect(ids.count == 1)
        #expect(await f.store.sessions(in: project.id).map(\.id) == Array(ids))
    }

    @Test func theProjectIsPublishedBeforeItsWorkspace() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bare(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        let workspace = try await f.manager.openProjectWorkspace(project.id)
        var named = false
        while let event = await events.next() {
            if case .projectUpserted(let upserted) = event.event, upserted.workspaceSessionID == workspace.id { named = true }
            if case .sessionUpserted(let session) = event.event, session.id == workspace.id { break }
        }
        #expect(named)
    }

    @Test(arguments: ["session", "project"])
    func aFailedSaveLeavesNeitherTheSessionNorTheField(table: String) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await bare(f)
        await f.store.flush()
        try StateRows.failWrites(f.paths, of: table)
        #expect(await refusal { try await f.manager.openProjectWorkspace(project.id) }?.code == .internalError)
        #expect(await f.store.project(project.id)?.workspaceSessionID == nil)
        #expect(await f.store.sessions(in: project.id).isEmpty)
        try StateRows.allowWrites(f.paths, of: table)
        let stored = try StateRows.read(f.paths)
        #expect(stored.sessions.isEmpty && stored.projects.allSatisfy { $0.workspaceSessionID == nil })
        let workspace = try await f.manager.openProjectWorkspace(project.id)
        #expect(await f.store.project(project.id)?.workspaceSessionID == workspace.id)
    }

    @Test func anUnknownOrRemovedProjectHasNone() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: false)
        #expect(await refusal { try await rig.f.manager.openProjectWorkspace(rig.project.id) }?.code == .notFound)
        #expect(await rig.f.store.session(rig.workspace.id) == nil)
        #expect(try StateRows.sessions(rig.f.paths).isEmpty)
        // Added again, the project gets a new one.
        let again = try #require(try await rig.f.manager.addProject(path: rig.f.repo.path).workspaceSessionID)
        #expect(again != rig.workspace.id)
    }

    @Test func anOpenDuringARemovalIsRefusedAndLeavesNoSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        await f.manager.setBeforeProjectCommitForTesting { [manager = f.manager] in
            await #expect(throws: ProtocolError.self) { try await manager.openProjectWorkspace(project.id) }
        }
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: false)
        #expect(await f.store.snapshot.sessions.isEmpty)
    }

    @Test func theRequestAnswersTheSession() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let f = rig.f
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        #expect(await handler.handle(.projectOpenWorkspace(ProjectTarget(projectID: rig.project.id))) == .session(rig.workspace))
    }

    // MARK: Load

    @Test func aRestartKeepsTheWorkspace() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let store = try await reloaded(rig.f)
        #expect(await store.project(rig.project.id)?.workspaceSessionID == rig.workspace.id)
        #expect(await store.session(rig.workspace.id) != nil)
    }

    /// What an older daemon, a hand edit or a lost row may leave.
    enum Stale: CaseIterable { case gone, archived, worktree, otherProject }

    @Test(arguments: Stale.allCases)
    func aFieldNamingNoUsableSessionIsClearedForGood(_ stale: Stale) async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let host = ManagerFixture.host
        var named = rig.workspace.id
        switch stale {
        case .gone: named = SessionID(host: host)
        case .archived: _ = try await rig.f.store.updateSession(named) { $0.status = .archived }
        case .worktree: _ = try await rig.f.store.updateSession(named) { $0.workspace = .worktree(path: "/w", branch: nil, baseRef: nil, owned: false) }
        case .otherProject:
            let folder = rig.f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let other = try await rig.f.manager.addProject(path: folder.path)
            named = try await rig.f.rootSession(in: other.id, named: "theirs").id
        }
        await rig.f.store.flush()
        try StateRows.editProject(rig.f.paths, rig.project.id) { $0["workspaceSessionID"] = named.description }
        let store = try await reloaded(rig.f)
        #expect(await store.project(rig.project.id)?.workspaceSessionID == nil)
        // Stored too: a session unarchived later must not become the workspace at the next start.
        #expect(try StateRows.projects(rig.f.paths).first { $0.id == rig.project.id }?.workspaceSessionID == nil)
    }

    /// A row this build can't read isn't a missing session: the stored field stays for the build that can.
    @Test func anUnreadableWorkspaceRowKeepsTheStoredField() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.store.flush()
        try StateRows.editSession(rig.f.paths, rig.workspace.id) { $0["status"] = 7 }
        let store = try await reloaded(rig.f)
        #expect(await store.project(rig.project.id)?.workspaceSessionID == nil)
        // Any later save of the project keeps it too.
        _ = try await store.updateProject(rig.project.id) { $0.trustedConfigHash = "h" }
        // Readable again, for the helper that decodes every row.
        try StateRows.editSession(rig.f.paths, rig.workspace.id) { $0["status"] = "idle" }
        let row = try #require(try StateRows.projects(rig.f.paths).first { $0.id == rig.project.id })
        #expect(row.workspaceSessionID == rig.workspace.id)
    }

    /// An older daemon renames it as an ordinary session.
    @Test func aNameThatDriftedFollowsTheProjectAgainAtLoad() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.store.updateSession(rig.workspace.id) { $0.name = "Custom" }
        let store = try await reloaded(rig.f)
        #expect(await store.session(rig.workspace.id)?.name == rig.project.name)
    }

    /// A full disk at start: the daemon loads with the stale field gone from memory.
    @Test func aClearThatCantBeSavedStillLoads() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.store.flush()
        try StateRows.editProject(rig.f.paths, rig.project.id) { $0["workspaceSessionID"] = SessionID(host: ManagerFixture.host).description }
        try StateRows.failWrites(rig.f.paths, of: "project")
        let store = try await reloaded(rig.f)
        let loaded = try #require(await store.project(rig.project.id))
        #expect(loaded.workspaceSessionID == nil)
    }

    @Test func aNewWorkspaceReplacesAnUnreadableOne() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.store.flush()
        try StateRows.editSession(rig.f.paths, rig.workspace.id) { $0["status"] = 7 }
        let store = try await reloaded(rig.f)
        let id = SessionID(host: ManagerFixture.host)
        _ = try await store.openWorkspace(of: rig.project.id) {
            Session(id: id, projectID: $0.id, name: $0.name, workspace: .root, status: .idle, agents: [], createdAt: Date(), lastActivityAt: Date())
        }
        _ = try await store.updateProject(rig.project.id) { $0.trustedConfigHash = "h" }
        try StateRows.editSession(rig.f.paths, rig.workspace.id) { $0["status"] = "idle" }
        #expect(try StateRows.projects(rig.f.paths).first { $0.id == rig.project.id }?.workspaceSessionID == id)
    }

    // MARK: Refusals and name

    @Test func archiveAndRenameAreRefusedWithAClearMessage() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let id = rig.workspace.id
        let archive = await refusal {
            try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: true, force: true))
        }
        #expect(archive?.code == .invalidRequest && archive?.message.contains("workspace") == true)
        let rename = await refusal { try await rig.f.manager.renameSession(SessionRenameParams(sessionID: id, name: "Mine")) }
        #expect(rename?.code == .invalidRequest && rename?.message.contains("workspace") == true)
        #expect(await rig.f.store.session(id) == rig.workspace)
    }

    @Test func aGeneratedNameNeverApplies() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let id = rig.workspace.id
        _ = try await rig.f.store.updateSession(id) {
            $0.namePending = true
            $0.retitle = Retitle(turnsLeft: 1, renameBranch: false, prompt: "p")
        }
        #expect(try await rig.f.manager.applyGeneratedName(SessionRenameParams(sessionID: id, name: "Generated")) == nil)
        #expect(try await rig.f.manager.applyRetitle(SessionRenameParams(sessionID: id, name: "Generated")) == nil)
        #expect(await rig.f.store.session(id)?.name == rig.project.name)
    }

    @Test func renamingTheProjectRenamesItsWorkspaceOnly() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.project.id, named: "other")
        _ = try await rig.f.manager.renameProject(ProjectRenameParams(projectID: rig.project.id, name: "Snout Two"))
        #expect(await rig.f.store.session(rig.workspace.id)?.name == "Snout Two")
        #expect(await rig.f.store.session(other.id)?.name == "other")
        // In one write: nothing waits for the deferred save.
        #expect(try StateRows.session(rig.f.paths, rig.workspace.id)?.name == "Snout Two")
    }

    @Test func aProjectRenameThatCantBeSavedLeavesBothNames() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.store.flush()
        try StateRows.failWrites(rig.f.paths, ofSession: rig.workspace.id)
        #expect(await refusal {
            try await rig.f.manager.renameProject(ProjectRenameParams(projectID: rig.project.id, name: "Snout Two"))
        }?.code == .internalError)
        #expect(await rig.f.store.project(rig.project.id)?.name == rig.project.name)
        #expect(await rig.f.store.session(rig.workspace.id)?.name == rig.project.name)
    }

    // MARK: Listed or counted

    @Test func theSidebarAndPanelsLeaveItOutAndSessionListKeepsIt() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.project.id, named: "other")
        #expect(await rig.f.store.sidebar.sessionOrder[rig.project.id] == [other.id])
        let project = try #require(await rig.f.store.project(rig.project.id))
        let sessions = await rig.f.store.sessions(in: project.id)
        let listed = PanelContextState.sessions(sessions, current: rig.workspace.id, in: project)
        #expect(listed.entries.map { $0["id"] } == [.string(other.id.description)])
        var given = PanelSessionsGiven()
        given.record(sessions, in: project)
        let workspaceCounts = given.changed(rig.workspace.id, to: rig.workspace), otherCounts = given.changed(other.id, to: nil)
        #expect(!workspaceCounts && otherCounts)
        // An agent elsewhere can message the workspace's, once it has one.
        #expect(try await rig.f.manager.listSessions(for: other.id).sessions.map(\.id) == [other.id])
        _ = try await rig.f.manager.createAgent(AgentCreateParams(sessionID: rig.workspace.id, prompt: "plan"))
        #expect(try await rig.f.manager.listSessions(for: other.id).sessions.map(\.id).contains(rig.workspace.id))
    }

    // MARK: Running work

    @Test func removingTheProjectNamesTheWorkspacesWorkAndForceDeletesItAll() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let terminal = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: rig.workspace.id, preset: nil, cols: 80, rows: 24))
        let refused = await refusal { try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: false) }
        #expect(refused?.code == .sessionBusy)
        #expect(refused?.message.contains("workspace") == true && refused?.message.contains("1 running terminal") == true)
        #expect(await rig.f.store.session(rig.workspace.id)?.terminals.first?.state == .running)
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: true)
        #expect(await rig.f.terminals.write(Data("\n".utf8), to: terminal.id) == false)
        #expect(await rig.f.store.session(rig.workspace.id) == nil)
        #expect(try StateRows.sessions(rig.f.paths).isEmpty)
    }

    @Test func aBackgroundTaskInItHoldsTheProjectFolder() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.store.updateSession(rig.workspace.id) {
            var agent = Agent(id: AgentID(host: ManagerFixture.host), conversationID: nil, previousConversationIDs: [])
            agent.runningTasks = 1
            $0.agents = [agent]
        }
        #expect(await rig.f.manager.work(inFolderOf: rig.project, others: [])?.contains(rig.project.name) == true)
    }

    /// Its agents use the project's defaults, and what they start is their child: its events come back to that agent.
    @Test func aSessionItsAgentStartedReportsBackToThatAgent() async throws {
        let rig = try await rig()
        let f = rig.f
        defer { Task { await f.agents.stop(await f.allSessions().flatMap { $0.agents.map(\.id) }); f.temp.remove() } }
        try f.fake.enqueue((1 ... 2).flatMap {
            ["#await", FakeLine.initialize(), FakeLine.text("ok \($0)", messageID: "msg_\($0)"), FakeLine.result("ok \($0)")]
        })
        let created = try await f.manager.createAgent(AgentCreateParams(sessionID: rig.workspace.id, prompt: "plan it"))
        let agent = try #require(created.agentID)
        #expect(created.promptError == nil && created.session.name == rig.project.name)
        #expect(await waitFor {
            let busy = await f.agents.isBusy([agent])
            return await f.store.session(rig.workspace.id)?.status == .idle && !busy
        })
        let parent = try await f.manager.spawningParent(rig.workspace.id, asker: agent)
        let child = try await f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "fix-a", workspace: .root), parentID: parent.id, startedBy: agent).session
        #expect(await f.store.sidebar.sessionOrder[rig.project.id] == [child.id])
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: child.id, state: .done, summary: "fixed the flake"))
        let line = try #require(try await f.fake.waitForStdinLine(containing: "fixed the flake"))
        #expect(line.contains("fix-a"))
        #expect(await f.store.session(rig.workspace.id)?.name == rig.project.name)
    }
}
