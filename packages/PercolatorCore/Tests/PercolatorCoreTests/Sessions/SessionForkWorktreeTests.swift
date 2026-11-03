import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private actor ForkLatch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@Suite(.timeLimit(.minutes(1))) struct SessionForkWorktreeTests {
    /// A worktree session (Percolator-made, owned) with the fixture installed.
    func worktreeSource(_ f: ManagerFixture) async throws -> Session {
        let project = try await f.manager.addProject(path: f.repo.path)
        let created = try await f.manager.createSession(SessionCreateParams(
            projectID: project.id, name: "work", workspace: .newWorktree(branch: nil, baseRef: nil)
        )).session
        try await f.installForkSource(created)
        return try #require(await f.store.session(created.id))
    }

    func path(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    @Test func aWorktreeSessionForksIntoTheSameWorktreeWithoutOwningIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let fork = try await f.fork(source).session
        guard case let .worktree(path, branch, baseRef, owned) = fork.workspace,
              case let .worktree(sourcePath, sourceBranch, _, _) = source.workspace else { Issue.record("expected worktrees"); return }
        #expect(path == sourcePath && branch == sourceBranch && baseRef == nil && !owned)
        let newID = try #require(fork.agents[0].conversationID)
        #expect(FileManager.default.fileExists(atPath: f.transcriptURL(for: newID, workspace: URL(fileURLWithPath: path)).path))

        // Removing the fork (worktree removal asked for) leaves the source's worktree in place.
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: fork.id, removeWorktree: true, force: true))
        #expect(FileManager.default.fileExists(atPath: sourcePath))
        #expect(await f.store.session(source.id)?.status != .archived)
    }

    @Test func aNewWorktreeStartsAtTheSourcesHeadWithItsUncommittedState() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let sourceURL = URL(fileURLWithPath: try path(source), isDirectory: true)
        try GitFixture.write("work in progress\n", to: "wip.txt", in: sourceURL)
        try await GitFixture.commitAll("source commit", in: sourceURL)
        try GitFixture.write("hello\nedited\n", to: "README.md", in: sourceURL)
        try GitFixture.write("untracked\n", to: "notes/todo.txt", in: sourceURL)
        let sourceHead = try await WorktreeService().headCommit(of: sourceURL)

        let fork = try await f.fork(source, workspace: .newWorktree(branch: "fork/try"), name: "try it").session
        guard case let .worktree(path, branch, baseRef, owned) = fork.workspace else { Issue.record("expected a worktree"); return }
        let forkURL = URL(fileURLWithPath: path, isDirectory: true)
        #expect(branch == "fork/try" && baseRef == sourceHead && owned)
        #expect(try await WorktreeService().headCommit(of: forkURL) == sourceHead)
        #expect(try String(contentsOf: forkURL.appending(path: "README.md"), encoding: .utf8) == "hello\nedited\n")
        #expect(try String(contentsOf: forkURL.appending(path: "notes/todo.txt"), encoding: .utf8) == "untracked\n")
        let newID = try #require(fork.agents[0].conversationID)
        let objects = ClaudeTranscriptFork.lines(of: try Data(contentsOf: f.transcriptURL(for: newID, workspace: forkURL)))
            .compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        #expect(objects.contains { $0["cwd"] as? String == forkURL.path && $0["gitBranch"] as? String == "fork/try" })
        // The source is untouched.
        #expect(try String(contentsOf: sourceURL.appending(path: "README.md"), encoding: .utf8) == "hello\nedited\n")
    }

    @Test func twoForksWithTheSameNameGetDistinctDirectories() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let first = try await f.fork(source, workspace: .newWorktree(branch: "fork-1"), name: "work fork").session
        let second = try await f.fork(source, workspace: .newWorktree(branch: "fork-2"), name: "work fork").session
        #expect(try path(first) != path(second))
    }

    @Test func aPathGitStillHasRegisteredIsSkippedThoughItsFolderIsGone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let root = URL(fileURLWithPath: try path(source), isDirectory: true).deletingLastPathComponent()
        let stale = root.appending(path: "stale-one", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "-b", "stale-branch", stale.path], in: f.repo)
        try FileManager.default.removeItem(at: stale)
        let fork = try await f.fork(source, workspace: .newWorktree(branch: "fork-stale"), name: "stale one").session
        #expect(URL(fileURLWithPath: try path(fork)).lastPathComponent == "stale-one-2")
    }

    @Test func anExistingOrInvalidBranchIsRefusedAndNothingIsMade() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        try await GitFixture.git(["branch", "taken"], in: f.repo)
        let before = await f.nonHomeSessions().count
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "taken")) } == .branchExists)
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "bad..name")) } == .invalidBranchName)
        #expect(await f.nonHomeSessions().count == before)
    }

    @Test func aFailedCopyOrTranscriptForkRemovesTheNewWorktreeAndBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let sourceURL = URL(fileURLWithPath: try path(source), isDirectory: true)
        let before = await f.nonHomeSessions().count
        let worktreesBefore = try await WorktreeService().list(repository: f.repo).count

        // The transcript fork fails (unknown reply) after the worktree was made.
        #expect(await forkErrorCode { try await f.fork(source, at: "msg_unknown", workspace: .newWorktree(branch: "gone-1")) } == .forkPointNotFound)
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "gone-1") == false)

        // The state copy fails (an unreadable untracked file).
        try GitFixture.write("secret\n", to: "locked.txt", in: sourceURL)
        let locked = sourceURL.appending(path: "locked.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "gone-2")) } == .gitFailed)
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "gone-2") == false)

        #expect(try await WorktreeService().list(repository: f.repo).count == worktreesBefore)
        #expect(await f.nonHomeSessions().count == before)
    }

    @Test func aRootSessionForksIntoANewWorktreeAtTheProjectsHead() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        try GitFixture.write("hello\nroot edit\n", to: "README.md", in: f.repo)
        let head = try await WorktreeService().headCommit(of: f.repo)
        let fork = try await f.fork(source, workspace: .newWorktree(branch: "from-root"), name: "from root").session
        guard case let .worktree(path, branch, baseRef, owned) = fork.workspace else { Issue.record("expected a worktree"); return }
        let forkURL = URL(fileURLWithPath: path, isDirectory: true)
        #expect(branch == "from-root" && baseRef == head && owned)
        #expect(try String(contentsOf: forkURL.appending(path: "README.md"), encoding: .utf8) == "hello\nroot edit\n")
        let newID = try #require(fork.agents[0].conversationID)
        #expect(FileManager.default.fileExists(atPath: f.transcriptURL(for: newID, workspace: forkURL).path))
        #expect(await f.store.session(source.id)?.workspace == .root)
    }

    @Test func aSourceArchivedOrLosingItsWorktreeMidForkRollsBackTheNewWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        let manager = f.manager, sessionID = source.id
        let worktreesBefore = try await WorktreeService().list(repository: f.repo).count
        let before = await f.nonHomeSessions().count

        await manager.setBeforeForkInsertForTesting {
            _ = try? await manager.archiveSession(SessionArchiveParams(sessionID: sessionID, removeWorktree: false, force: true))
        }
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "mid-1")) } == .invalidRequest)
        #expect(try await WorktreeService().branchExists(repository: f.repo, branch: "mid-1") == false)
        #expect(try await WorktreeService().list(repository: f.repo).count == worktreesBefore)

        // A `.same` fork whose source worktree vanishes: worktreeMissing, nothing inserted.
        try await f.store.updateSession(source.id) { $0.status = .idle }
        let sourcePath = try path(source)
        // The `.same` fork writes its transcript beside the source's (same workspace folder).
        let folder = f.transcriptURL(for: ManagerFixture.forkSourceID, workspace: URL(fileURLWithPath: sourcePath, isDirectory: true))
            .deletingLastPathComponent()
        let transcriptsBefore = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        await manager.setBeforeForkInsertForTesting { try? FileManager.default.removeItem(atPath: sourcePath) }
        #expect(await forkErrorCode { try await f.fork(source) } == .worktreeMissing)
        await manager.setBeforeForkInsertForTesting(nil)
        #expect(await f.nonHomeSessions().count == before)
        // The transcript it wrote is gone again; the source's stays.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == transcriptsBefore)
        #expect(transcriptsBefore == ["\(ManagerFixture.forkSourceID).jsonl"])
    }

    @Test func aMissingSourceWorktreeIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        try FileManager.default.removeItem(atPath: try path(source))
        #expect(await forkErrorCode { try await f.fork(source) } == .worktreeMissing)
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "x")) } == .worktreeMissing)
    }

    @Test func aRootSessionOfANonGitProjectCantForkIntoAWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        let source = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root)).session
        try await f.installForkSource(source)
        #expect(await forkErrorCode { try await f.fork(source, workspace: .newWorktree(branch: "b")) } == .invalidRequest)
        // Same workspace still works outside git (gitBranch lines left as they were).
        #expect(try await f.fork(source).session.workspace == .root)
    }

    @Test func aForkIntoAProjectBeingRemovedIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let source = try await worktreeSource(f)
        // A create held before its worktree keeps the removal marked while it waits.
        let arrived = ForkLatch(), release = ForkLatch()
        await f.manager.setBeforeWorktreeAddForTesting { _ in
            await arrived.open()
            await release.wait()
        }
        let creating = Task {
            try await f.manager.createSession(SessionCreateParams(
                projectID: source.projectID, name: "racer", workspace: .newWorktree(branch: nil, baseRef: nil)
            ))
        }
        await arrived.wait()
        await f.manager.setBeforeWorktreeAddForTesting(nil)
        let removing = Task { try await f.manager.removeProject(source.projectID, removeWorktrees: false, force: true) }
        #expect(await TerminalProbe.eventually { await f.manager.isRemoving(source.projectID) })
        #expect(await forkErrorCode { try await f.fork(source) } == .notFound)
        await release.open()
        _ = try await creating.value
        _ = try await removing.value
    }
}
