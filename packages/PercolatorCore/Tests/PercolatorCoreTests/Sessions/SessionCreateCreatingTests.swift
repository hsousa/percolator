import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #667: a session that needs a checkout is shown as `.creating` before `git worktree add` runs, and a failed checkout
/// leaves no session, worktree or branch.
@Suite(.timeLimit(.minutes(1))) struct SessionCreateCreatingTests {
    /// What the `beforeWorktreeAdd` hook saw.
    private actor Seen {
        var sessions: [Session] = []
        var worktreeExisted: Bool?
        var archiveError: ProtocolError.Code?
        func record(_ sessions: [Session], existed: Bool) {
            self.sessions = sessions
            worktreeExisted = existed
        }
        func recordArchive(_ code: ProtocolError.Code?) { archiveError = code }
    }

    private func create(_ f: ManagerFixture, _ project: Project, name: String, workspace: WorkspaceRequest? = nil) async throws -> SessionCreated {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: workspace))
    }

    /// This session's `session.upserted` statuses and whether `session.removed` came, read until `done` says so.
    /// The session is the one named `name` (the first upsert carrying it), or `id` when known.
    private func statuses(
        named name: String? = nil, id: SessionID? = nil, in events: AsyncStream<SequencedEvent>,
        until done: ([SessionStatus], Bool) -> Bool
    ) async -> (statuses: [SessionStatus], removed: Bool) {
        var statuses: [SessionStatus] = []
        var removed = false
        var tracked = id
        for await sequenced in events {
            switch sequenced.event {
            case .sessionUpserted(let session) where tracked == session.id || (tracked == nil && session.name == name):
                tracked = session.id
                statuses.append(session.status)
            case .sessionRemoved(let removal) where removal.sessionID == tracked:
                removed = true
            default: break
            }
            if done(statuses, removed) { break }
        }
        return (statuses, removed)
    }

    @Test func aClientMintedSessionIdIsUsedAndAReusedOrForeignOneRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let id = SessionID(host: ManagerFixture.host)
        let created = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Mine", workspace: .root, sessionID: id))
        #expect(created.session.id == id)
        for bad in [id, SessionID(host: HostID(rawValue: "elsewhere")), SessionID(host: ManagerFixture.host, local: "not-a-uuid")] {
            await #expect(throws: ProtocolError.self) {
                try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Other", workspace: .root, sessionID: bad))
            }
        }
    }

    @Test func aWorktreeSessionIsPublishedAsCreatingBeforeTheCheckoutThenIdle() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let seen = Seen()
        let store = f.store
        await f.manager.setBeforeWorktreeAddForTesting { directory in
            let sessions = await store.snapshot.sessions
            await seen.record(sessions, existed: FileManager.default.fileExists(atPath: directory.path))
        }
        let events = f.hub.subscribe()

        let created = try await create(f, project, name: "Slow")

        let during = await seen.sessions
        #expect(during.map(\.id) == [created.session.id])
        #expect(during.first?.status == .creating)
        #expect(during.first?.workspace == created.session.workspace)
        #expect(await seen.worktreeExisted == false)
        #expect(created.session.status == .idle)
        let observed = await statuses(named: "Slow", in: events) { statuses, _ in statuses.last == .idle }
        #expect(observed.statuses == [.creating, .idle])
        guard case let .worktree(path, _, _, _) = created.session.workspace else { Issue.record("not a worktree"); return }
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func aSessionBeingCreatedRefusesAnArchive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let seen = Seen()
        let store = f.store, manager = f.manager
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            guard let session = await store.snapshot.sessions.first(where: { $0.status == .creating }) else {
                await seen.recordArchive(nil)
                return
            }
            do {
                _ = try await manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
                await seen.recordArchive(nil)
            } catch let error as ProtocolError {
                await seen.recordArchive(error.code)
            } catch {
                await seen.recordArchive(nil)
            }
        }

        let created = try await create(f, project, name: "Busy")

        #expect(await seen.archiveError == .sessionBusy)
        #expect(await f.store.session(created.session.id)?.status == .idle)
        // Released once ready: the archive goes through now.
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: true))
        #expect(archived.status == .archived)
    }

    @Test func aRootSessionIsStoredIdleAtOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let events = f.hub.subscribe()

        let created = try await create(f, project, name: "Here", workspace: .root)

        #expect(created.session.status == .idle)
        let observed = await statuses(named: "Here", in: events) { statuses, _ in !statuses.isEmpty }
        #expect(observed.statuses == [.idle])
    }

    @Test func aFailedCheckoutRemovesTheSessionAndLeavesTheBranchAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // A typed branch that already exists: `git worktree add -b` refuses it after the session was stored.
        _ = try await Git().run(["branch", "taken"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let events = f.hub.subscribe()

        await #expect(throws: ProtocolError.self) {
            try await create(f, project, name: "Clash", workspace: .newWorktree(branch: "taken", baseRef: nil))
        }

        let observed = await statuses(named: "Clash", in: events) { _, removed in removed }
        #expect(observed.statuses == [.creating])
        #expect(observed.removed)
        #expect(await f.allSessions().isEmpty)
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "taken"))
        let directory = f.paths.worktreesRoot.appending(path: "snout/clash", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        // Gone from disk too: a reload doesn't bring it back.
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.snapshot.sessions.allSatisfy { $0.name != "Clash" })
        // And the project is free for the next create.
        let next = try await create(f, project, name: "Next")
        #expect(next.session.status == .idle)
    }

    @Test func aReadyUpsertThatCantBeSavedRemovesTheWorktreeAndItsBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        // Once the `.creating` session is stored, the sessions file becomes unwritable: the `.idle` save fails (and so
        // does the removal's, which is logged).
        let sessionsFile = f.paths.projectDirectory(project.id).appending(path: "sessions.json")
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            try? FileManager.default.removeItem(at: sessionsFile)
            try? FileManager.default.createDirectory(at: sessionsFile, withIntermediateDirectories: true)
            try? Data("x".utf8).write(to: sessionsFile.appending(path: "blocker"))
        }

        let events = f.hub.subscribe()

        await #expect(throws: (any Error).self) { try await create(f, project, name: "Unsaved") }

        // Gone from the store and from clients too, though the file couldn't be written.
        #expect(await f.allSessions().isEmpty)
        let observed = await statuses(named: "Unsaved", in: events) { _, removed in removed }
        #expect(observed.statuses == [.creating] && observed.removed)

        let directory = f.paths.worktreesRoot.appending(path: "snout/unsaved", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "unsaved") == false)
        #expect(try await WorktreeService().list(repository: f.repo).allSatisfy { !$0.path.hasSuffix("/unsaved") })
    }

    @Test func aCreateInterruptedByARestartIsDroppedWithItsCheckout() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature/mine"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let lost = try await create(f, project, name: "Lost").session
        let made = try await create(f, project, name: "Made").session
        let theirs = try await create(f, project, name: "Theirs", workspace: .existingBranch(name: "feature/mine")).session
        let ready = try await create(f, project, name: "Ready").session
        // As a daemon that died mid-create left them: still `.creating`, one before its checkout made the folder.
        for id in [lost.id, made.id, theirs.id] { try await f.store.updateSession(id) { $0.status = .creating } }
        func path(_ session: Session) -> String? {
            guard case let .worktree(path, _, _, _) = session.workspace else { return nil }
            return path
        }
        let lostPath = try #require(path(lost)), madePath = try #require(path(made)), theirsPath = try #require(path(theirs))
        _ = try await Git().run(["worktree", "remove", "--force", lostPath], in: f.repo)
        let events = f.hub.subscribe()

        try await f.manager.reconcile()

        for session in [lost, made, theirs] { #expect(await f.store.session(session.id) == nil) }
        #expect(await f.store.session(ready.id)?.status == .idle)
        let observed = await statuses(id: lost.id, in: events) { _, removed in removed }
        #expect(observed.removed && observed.statuses.isEmpty)
        let worktrees = WorktreeService()
        // No folder: the branch may not be Percolator's, so it stays.
        #expect(try await worktrees.branchExists(repository: f.repo, branch: "lost"))
        // A folder: the (possibly partial) checkout goes, and the branch made for it.
        #expect(!FileManager.default.fileExists(atPath: madePath))
        #expect(try await worktrees.branchExists(repository: f.repo, branch: "made") == false)
        // The person's branch is never deleted, only the worktree made for it.
        #expect(!FileManager.default.fileExists(atPath: theirsPath))
        #expect(try await worktrees.branchExists(repository: f.repo, branch: "feature/mine"))
        let registered = try await worktrees.list(repository: f.repo).map { URL(fileURLWithPath: $0.path).lastPathComponent }
        #expect(!registered.contains("made") && !registered.contains("feature-mine"))
        #expect(registered.contains("ready"))
    }

    @Test func removingASessionPersistsAndPublishes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let kept = try await create(f, project, name: "Kept", workspace: .root).session
        let gone = try await create(f, project, name: "Gone", workspace: .root).session
        let events = f.hub.subscribe()

        try await f.store.removeSession(gone.id)

        #expect(await f.store.session(gone.id) == nil)
        for await sequenced in events {
            if case .sessionRemoved(let removal) = sequenced.event {
                #expect(removal == SessionRemoved(sessionID: gone.id, projectID: project.id))
                break
            }
        }
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(gone.id) == nil)
        #expect(await reloaded.session(kept.id) != nil)
        await #expect(throws: StateError.self) { try await f.store.removeSession(gone.id) }
    }
}
