import Foundation
import Testing
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// Opens once; every waiter (before or after) goes on.
private actor Latch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Returns once opened; a cancelled waiter (a time limit) opens it, so the test ends instead of hanging the run.
    func wait() async {
        if opened { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { await self.open() }
        }
    }

    /// Runs `body`; a test cancelled meanwhile (a time limit) opens the latch, so the work it holds (in a task the time
    /// limit doesn't cancel) ends and the test with it, instead of hanging the run.
    nonisolated func openingOnCancel(_ body: () async throws -> Void) async rethrows {
        try await withTaskCancellationHandler(operation: body) { Task { await self.open() } }
    }
    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

private actor HookRecorder {
    private(set) var calls: [(ids: [SessionID], committed: Bool)] = []
    func record(_ ids: [SessionID], committed: Bool) { calls.append((ids, committed)) }
}

@Suite(.timeLimit(.minutes(1))) struct ProjectRemoveTests {
    @Test(.timeLimit(.minutes(1)))
    func removingAProjectStopsItsConfigWatchAndForgetsItsSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        await f.manager.startConfigWatcher(watching: fake)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(await f.manager.configWatcher?.watchedProjects == [project.id])
        _ = try await remove(f, project.id)
        #expect(await f.manager.configWatcher?.watchedProjects.isEmpty == true)
        #expect(await f.manager.projectSettings.rememberedProjects.isEmpty)
        await f.manager.stopConfigWatcher()
    }

    private func remove(_ f: ManagerFixture, _ id: ProjectID, force: Bool = false) async throws -> ProjectRemoval {
        try await f.manager.removeProject(id, removeWorktrees: false, force: force)
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return nil }
    }

    @Test(.timeLimit(.minutes(1)))
    func anIdleProjectGoesWithItsSessionsArchivedOnesAndItsStateFolder() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root))
        let old = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "old", workspace: .root)).session
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: old.id, removeWorktree: false, force: false))
        let directory = f.paths.projectDirectory(project.id)
        #expect(FileManager.default.fileExists(atPath: directory.path))

        let removal = try await remove(f, project.id)
        #expect(removal == ProjectRemoval(projectID: project.id, keptWorktrees: []))
        #expect(await f.store.project(project.id) == nil)
        #expect(await f.store.sessions(in: project.id).isEmpty)
        #expect(await f.store.session(old.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAProjectDeletesItsPoolAndTrustedFileRowsOnly() async throws {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        defer { f.temp.remove() }
        try "{}".write(to: f.repo.appending(path: ".mcp.json"), atomically: true, encoding: .utf8)
        try await GitFixture.commitAll("mcp", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let status = try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
        _ = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "pooled", workspace: .newWorktree(branch: nil, baseRef: nil)))
        try seedRow(f.database, .worktreeSlot, owner: "other", id: "/other/ptr-01", #"{"path":"/other/ptr-01"}"#)
        try seedRow(f.database, .trustedFiles, id: "other", #"{"files":[]}"#)
        // #1663: the image hosts of its own panels go too, the host panels' stay.
        try seedRow(f.database, .panelImageHost, owner: project.id.local, id: "prs", #"["a.example"]"#)
        try seedRow(f.database, .panelImageHost, id: "prs", #"["b.example"]"#)
        #expect(try storedRows(f.database, .worktreeSlot, owner: project.id.local).count == 1)
        #expect(try storedRows(f.database, .trustedFiles).keys.sorted() == ["other", project.id.local].sorted())

        _ = try await remove(f, project.id, force: true)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(try storedRows(f.database, .worktreeSlot, owner: project.id.local).isEmpty)
        #expect(try storedRows(f.database, .worktreeSlot).keys.sorted() == ["/other/ptr-01"])
        #expect(try storedRows(f.database, .trustedFiles).keys.sorted() == ["other"])
        #expect(try storedRows(f.database, .panelImageHost) == ["prs": #"["b.example"]"#])
    }

    /// The rows are cleanup: failing to delete them never fails a committed removal.
    @Test(.timeLimit(.minutes(1)))
    func aRemovalSucceedsWhenItsRowsCantBeDeleted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try seedRow(f.database, .worktreeSlot, owner: project.id.local, id: "/gone/ptr-01", #"{"path":"/gone/ptr-01"}"#)
        try f.database.blockWrites(to: .worktreeSlot)
        _ = try await remove(f, project.id, force: true)
        #expect(await f.store.project(project.id) == nil)
        #expect(try storedRows(f.database, .worktreeSlot, owner: project.id.local).count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectsAttachmentsGoWithIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let agent = AgentID(host: ManagerFixture.host, local: "a")
        let store = AttachmentStore(paths: f.paths, host: ManagerFixture.host)
        let location = try store.location(project: project.id, agent: agent)
        let upload = try store.makeUploadFile(in: location)
        try Data("x".utf8).write(to: upload)
        _ = try await store.commit(upload: upload, in: location, id: AttachmentID(hashing: Data("x".utf8)), name: "x", mimeType: "x/y", kind: .file, size: 1)
        let attachments = f.paths.projectDirectory(project.id).appending(path: "attachments")
        #expect(FileManager.default.fileExists(atPath: attachments.path))
        _ = try await remove(f, project.id)
        #expect(!FileManager.default.fileExists(atPath: attachments.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func theRemovalIsPublishedThenTheOrder() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await remove(f, project.id)
        var removed: ProjectRemoved?
        while removed == nil, let event = await events.next() {
            if case let .projectRemoved(payload) = event.event { removed = payload }
        }
        #expect(removed == ProjectRemoved(projectID: project.id))
        #expect(await events.next()?.event == .sidebar(SidebarLayout()))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownProjectAndASecondRemovalAreNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        #expect(await code { try await remove(f, ProjectID(host: ManagerFixture.host, local: "nope")) } == .notFound)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await remove(f, project.id)
        #expect(await code { try await remove(f, project.id) } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func twoRemovalsAtOnceRemoveOnceAndTheOtherIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        async let first = code { try await remove(f, project.id) }
        async let second = code { try await remove(f, project.id) }
        let codes = await [first, second]
        #expect(codes.filter { $0 == nil }.count == 1)
        #expect(codes.filter { $0 == .notFound }.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorkingAgentRefusesAPlainRemovalAndForceStopsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("Done"), FakeLine.result("Done")])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)

        #expect(await code { try await remove(f, session.projectID) } == .sessionBusy)
        #expect(await f.store.project(session.projectID) != nil)
        #expect(await f.agents.isBusy([agent]))

        _ = try await remove(f, session.projectID, force: true)
        #expect(await f.store.project(session.projectID) == nil)
        #expect(await f.agents.isBusy([agent]) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningTerminalRefusesAPlainRemovalAndForceStopsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let terminal = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        #expect(await f.terminals.write(Data("\n".utf8), to: terminal.id))

        #expect(await code { try await remove(f, session.projectID) } == .sessionBusy)
        #expect(await f.store.session(session.id)?.terminals.first?.state == .running)

        _ = try await remove(f, session.projectID, force: true)
        #expect(await f.terminals.write(Data("\n".utf8), to: terminal.id) == false)
    }

    /// #1253: a background task alone is live work, as for the daemon's drain and the client's Remove Project dialog.
    @Test(.timeLimit(.minutes(1)))
    func aBackgroundTaskAloneRefusesAPlainRemovalAndForceRemoves() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].runningTasks = 1 }

        #expect(await code { try await remove(f, session.projectID) } == .sessionBusy)
        #expect(await f.store.project(session.projectID) != nil)

        _ = try await remove(f, session.projectID, force: true)
        #expect(await f.store.project(session.projectID) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionsLeftoverWorkNeverCountsAsLive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let old = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "old", workspace: .root)).session
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: old.id, removeWorktree: false, force: false))
        #expect(try await remove(f, project.id).projectID == project.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartFindsNothingAndNoHomeIsMadeAgain() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await remove(f, project.id)

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.project(project.id) == nil)
        #expect(await reloaded.snapshot.sessions.isEmpty)
        #expect(await f.store.projects.isEmpty)
        #expect(await f.store.snapshot.sessions.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func reAddingTheFolderMakesAFreshProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let first = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.updateProjectSetting(UpdateProjectSettingParams(projectID: first.id, key: .tint, user: .set(.string("#112233"))))
        _ = try await remove(f, first.id)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id != first.id)
        #expect(again.userSettings == nil && again.settings?[.tint].user == .string("#112233")) // fresh project; the repo's local file is never touched
        #expect(await f.store.listedSessions(in: again.id).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theProjectFolderAndItsConfigAreUntouched() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let config = #"{"terminals": {}}"#
        try config.write(to: f.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
        let readme = try String(contentsOf: f.repo.appending(path: "README.md"), encoding: .utf8)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await remove(f, project.id)
        #expect(try String(contentsOf: f.repo.appending(path: ".percolator.json"), encoding: .utf8) == config)
        #expect(try String(contentsOf: f.repo.appending(path: "README.md"), encoding: .utf8) == readme)
        #expect(FileManager.default.fileExists(atPath: f.repo.appending(path: ".git").path))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCreateInFlightFinishesFirstAndOneAfterTheMarkIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let arrived = Latch(), release = Latch()
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            await arrived.open()
            await release.wait()
        }
        let creating = Task {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "racer", workspace: .newWorktree(branch: nil, baseRef: nil)))
        }
        await arrived.wait()
        let removing = Task { try await f.manager.removeProject(project.id, removeWorktrees: false, force: false) }
        await release.openingOnCancel {
            #expect(await TerminalProbe.eventually { await f.manager.isRemoving(project.id) })
            let late = await code {
                try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "late", workspace: .root))
            }
            #expect(late == .notFound)
        }

        await release.open()
        let created = try await creating.value.session
        #expect(try await removing.value.projectID == project.id)
        #expect(await f.store.session(created.id) == nil)
        #expect(await f.store.project(project.id) == nil)
        #expect(await f.manager.isRemoving(project.id) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func addingTheFolderDuringItsRemovalIsBusyAndAfterwardsMakesANewProjectWithItsSettingsRestored() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) { $0.trustedConfigHash = "abc" }
        _ = try await f.manager.updateProjectSetting(UpdateProjectSettingParams(projectID: project.id, key: .tint, user: .set(.string("#112233"))))
        // A create held before its worktree keeps the (forced) removal waiting while it is marked.
        let arrived = Latch(), release = Latch()
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            await arrived.open()
            await release.wait()
        }
        let creating = Task {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "racer", workspace: .newWorktree(branch: nil, baseRef: nil)))
        }
        await arrived.wait()
        let removing = Task { try await f.manager.removeProject(project.id, removeWorktrees: false, force: true) }
        await release.openingOnCancel {
            #expect(await TerminalProbe.eventually { await f.manager.isRemoving(project.id) })
            #expect(await code { try await f.manager.addProject(path: f.repo.path) } == .sessionBusy)
            #expect(await f.store.projects.map(\.id) == [project.id])
        }

        await release.open()
        _ = try await creating.value
        _ = try await removing.value
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id != project.id)
        #expect(again.userSettings == nil && again.settings?[.tint].user == .string("#112233")) // fresh project; the repo's local file is never touched
        #expect(again.trustedConfigHash == "abc") // host settings are remembered and restored (#250)
        #expect(await f.store.listedSessions(in: again.id).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedRemovalUnmarksTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        #expect(await code { try await remove(f, session.projectID) } == .sessionBusy)
        #expect(await f.manager.isRemoving(session.projectID) == false)
        // Creates work again.
        _ = try await f.manager.createSession(SessionCreateParams(projectID: session.projectID, name: "after", workspace: .root))
        _ = try await remove(f, session.projectID, force: true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theHookGetsEverySessionOnceTheRemovalIsCommitted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let extra = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        let old = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "old", workspace: .root)).session
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: old.id, removeWorktree: false, force: false))
        let recorder = HookRecorder()
        let store = f.store
        await f.manager.setSessionsRemovedHook { ids in
            await recorder.record(ids, committed: await store.project(project.id) == nil)
        }
        _ = try await remove(f, project.id)
        let calls = await recorder.calls
        #expect(calls.count == 1)
        #expect(Set(calls.first?.ids ?? []) == Set([extra.id, old.id, try #require(project.workspaceSessionID)]))
        #expect(calls.first?.committed == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theStoreRefusesAnUnknownProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let unknown = ProjectID(host: ManagerFixture.host, local: "nope")
        await #expect(throws: StateError.unknownProject(unknown)) { try await f.store.removeProject(unknown) }
    }

    /// The commit (the database transaction) fails: `internalError`, the project stays loaded and on disk, unmarked,
    /// and a later removal succeeds.
    @Test(.timeLimit(.minutes(1)))
    func aFailedCommitKeepsTheProjectAndALaterRemovalSucceeds() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try StateRows.failWrites(f.paths, of: "project")
        let directory = f.paths.projectDirectory(project.id)

        #expect(await code { try await remove(f, project.id, force: true) } == .internalError)
        #expect(await f.store.project(project.id) != nil)
        #expect(FileManager.default.fileExists(atPath: directory.path))
        #expect(await f.manager.isRemoving(project.id) == false)

        try StateRows.allowWrites(f.paths, of: "project")
        _ = try await remove(f, project.id, force: true)
        #expect(await f.store.project(project.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// An agent waiting on a permission is live work even when no turn is stored for it (`agents.isBusy` alone sees it).
    @Test(.timeLimit(.minutes(1)))
    func anAgentWaitingOnAPermissionRefusesAPlainRemoval() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).pendingRequests.count == 1 })
        // Only the runner's pending request is left to see.
        let stored = try await f.store.updateSession(session.id) { for index in $0.agents.indices { $0.agents[index].turn = nil } }
        #expect(LiveWork.count(in: [stored]).busyAgents == 0)

        #expect(await code { try await remove(f, session.projectID) } == .sessionBusy)
        #expect(await f.store.project(session.projectID) != nil)
        _ = try await remove(f, session.projectID, force: true)
        #expect(await f.agents.isBusy([agent]) == false)
    }

    /// Requests that need a session's guard while the removal holds it are refused at once, not left waiting.
    @Test(.timeLimit(.minutes(1)))
    func guardedRequestsDuringTheRemovalAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        let arrived = Latch(), release = Latch()
        await f.manager.setBeforeProjectCommitForTesting {
            await arrived.open()
            await release.wait()
        }
        let removing = Task { try await f.manager.removeProject(project.id, removeWorktrees: false, force: false) }
        await arrived.wait()

        await release.openingOnCancel {
            let open = await code { try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24)) }
            #expect(open == .sessionBusy)
            let archive = await code {
                try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
            }
            #expect(archive == .sessionBusy)
            #expect(await f.manager.operationWaiterCount(session.id) == 0)
            #expect(await f.store.session(session.id)?.terminals.isEmpty == true)
        }

        await release.open()
        #expect(try await removing.value.projectID == project.id)
        #expect(await f.store.session(session.id) == nil)
    }
}
