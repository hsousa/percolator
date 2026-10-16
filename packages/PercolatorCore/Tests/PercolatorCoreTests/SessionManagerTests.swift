import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct SessionManagerTests {
    @Test func addProjectDetectsGitRootAndIsIdempotent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let sub = f.repo.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let project = try await f.manager.addProject(path: sub.path)
        #expect(project.path == f.repo.path)
        #expect(project.name == "snout")
        #expect(project.isGitRepository)
        #expect(project.id.host == ManagerFixture.host)
        #expect(try await f.manager.addProject(path: f.repo.path) == project)
        #expect(await f.store.projects.count == 1)
    }

    @Test func addProjectPathMatchesGitToplevel() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let toplevel = try await Git().run(["rev-parse", "--show-toplevel"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.path == toplevel.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func canonicalizedResolvesMissingPathsThroughExistingAncestor() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let missing = temp.url.appending(path: "a/b", directoryHint: .isDirectory)
        #expect(missing.canonicalized.path == missing.path)
        #expect(URL(fileURLWithPath: "/tmp/definitely-missing-\(UUID().uuidString)").canonicalized.path.hasPrefix("/private/tmp/"))
    }

    @Test func addProjectAcceptsPlainFolders() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(project.isGitRepository == false)
    }

    @Test func addProjectRejectsMissingPaths() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await #expect(throws: ProtocolError.self) { try await f.manager.addProject(path: "/definitely/not/here") }
    }

    @Test func createsRootSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
        #expect(session.workspace == .root)
        #expect(session.status == .idle)
        #expect(session.agents.count == 1)
        #expect(await f.store.session(session.id) == session)
    }

    @Test func createsWorktreeSessionUsingConfig() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try #"{"worktrees": {"branchPrefix": "hugo/"}}"#.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
        let project = try await f.manager.addProject(path: f.repo.path)

        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: nil))
        guard case let .worktree(path, branch, baseRef, owned) = session.workspace else {
            Issue.record("expected a worktree workspace")
            return
        }
        #expect(branch == "hugo/fix-sync")
        #expect(baseRef == "HEAD")
        #expect(owned)
        #expect(path == f.paths.worktreesRoot.appending(path: "snout/fix-sync").path)
        #expect(FileManager.default.fileExists(atPath: path + "/README.md"))
    }

    @Test func rejectsDuplicateWorktreeFolder() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "dup", workspace: .newWorktree(branch: nil, baseRef: nil)))
        await #expect(throws: ProtocolError.self) {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "dup", workspace: .newWorktree(branch: "other", baseRef: nil)))
        }
    }

    @Test func adoptsExistingWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let external = f.temp.url.appending(path: "external-wt", directoryHint: .isDirectory)
        try await WorktreeService().add(repository: f.repo, path: external, branch: "external", baseRef: "HEAD")
        let project = try await f.manager.addProject(path: f.repo.path)

        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "external", workspace: .existingWorktree(path: external.path)))
        #expect(session.workspace == .worktree(path: external.path, branch: "external", baseRef: nil, owned: false))
    }

    @Test func adoptingADetachedWorktreeStoresNoBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let detached = f.temp.url.appending(path: "detached", directoryHint: .isDirectory)
        try await Git().run(["worktree", "add", "--detach", detached.path, "HEAD"], in: f.repo)
        let session = try await f.manager.createSession(SessionCreateParams(
            projectID: project.id, name: "Detached", workspace: .existingWorktree(path: detached.path)
        ))
        #expect(session.workspace == .worktree(path: detached.canonicalized.path, branch: nil, baseRef: nil, owned: false))
    }

    @Test(arguments: [
        WorkspaceRequest.newWorktree(branch: "-f", baseRef: nil),
        WorkspaceRequest.newWorktree(branch: "@{-1}", baseRef: nil),
        WorkspaceRequest.newWorktree(branch: "ok", baseRef: "--no-checkout"),
    ])
    func optionLikeRefsAreRejectedAndCreateNothing(workspace: WorkspaceRequest) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        await #expect(throws: ProtocolError.self) {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "inject", workspace: workspace))
        }
        #expect(await f.store.snapshot.sessions.isEmpty)
        let branches = try await Git().run(["branch", "--list"], in: f.repo)
        #expect(!branches.contains("ok") && !branches.contains("-f"))
        let worktrees = try await WorktreeService().list(repository: f.repo)
        #expect(worktrees.count == 1)
    }

    @Test func worktreesRequireGit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        await #expect(throws: ProtocolError.self) {
            try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "x", workspace: .newWorktree(branch: nil, baseRef: nil)))
        }
        let defaulted = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "y", workspace: nil))
        #expect(defaulted.workspace == .root)
    }

    @Test func archiveRemovesOwnedWorktreeAndBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil)))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path) == false)
        let branches = try await Git().run(["branch", "--list", "temp"], in: f.repo)
        #expect(branches.isEmpty)
    }

    @Test func archivingAnArchivedSessionReturnsItUnchanged() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "temp", workspace: .newWorktree(branch: nil, baseRef: nil)))
        let params = SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false)
        let first = try await f.manager.archiveSession(params)
        let second = try await f.manager.archiveSession(params)
        #expect(second.status == .archived)
        #expect(second == first)
    }

    @Test func archiveRefusesDirtyWorktreeUnlessForced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "dirty", workspace: .newWorktree(branch: nil, baseRef: nil)))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)

        await #expect(throws: ProtocolError(code: .workspaceDirty, message: "dirty has uncommitted changes")) {
            try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        }
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path) == false)
    }

    @Test func archiveRefusesUnmergedBranchBeforeRemovingAnything() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "unmerged", workspace: .newWorktree(branch: nil, baseRef: nil)))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected worktree"); return }
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        try "work\n".write(toFile: path + "/work.txt", atomically: true, encoding: .utf8)
        let git = Git()
        try await git.run(["add", "."], in: worktree)
        try await git.run([
            "-c", "user.name=Percolator", "-c", "user.email=percolator@example.com",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
            "commit", "-m", "work",
        ], in: worktree)

        await #expect(throws: ProtocolError.self) {
            try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        }
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(await f.store.session(session.id)?.status != .archived)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path) == false)
    }

    @Test func existingWorktreeOnMissingRepositoryThrowsProtocolError() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try FileManager.default.removeItem(at: f.repo)
        do {
            _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "x", workspace: .existingWorktree(path: f.temp.url.path)))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .gitFailed || error.code == .notFound)
        }
    }

    @Test func reconcileMarksMissingWorktreesAndInterruptedTurns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let wt = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "gone", workspace: .newWorktree(branch: nil, baseRef: nil)))
        let created = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
        let root = try await f.store.updateSession(created.id) { $0.status = .running; $0.agents[0].claudeSessionID = "c1" }
        guard case let .worktree(path, _, _, _) = wt.workspace else { Issue.record("expected worktree"); return }
        try FileManager.default.removeItem(atPath: path)

        try await f.manager.reconcile()
        #expect(await f.store.session(wt.id)?.status == .missing)
        let interrupted = try #require(await f.store.session(root.id))
        #expect(interrupted.status == .stopped)
        #expect(interrupted.agents[0].lastExit == AgentExit(reason: .daemonRestart, message: "percolatord stopped during this turn", at: ManagerFixture.now))
    }

    @Test func mutationsPublishEvents() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let events = f.hub.subscribe()
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.event == .projectUpserted(project))
        #expect(await iterator.next()?.event == .sessionUpserted(session))
    }

    @Test func concurrentAddsOfOnePathMakeOneProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        async let first = f.manager.addProject(path: f.repo.path)
        async let second = f.manager.addProject(path: f.repo.path)
        let (a, b) = try await (first, second)
        #expect(a.id == b.id)
        #expect(await f.store.projects.count == 1)
    }

    @Test func archivingABusySessionIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Busy", workspace: .root))
        try await f.manager.beginOperation(on: session.id)
        await #expect(throws: ProtocolError(code: .sessionBusy, message: "Busy is busy with another operation")) {
            _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        }
        await f.manager.endOperation(on: session.id)
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.status == .archived)
    }
}
