import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Deletes a trashed folder only once released; records what it was asked for.
final class GatedTrashDeleter: Sendable {
    private struct State {
        var asked: [URL] = []
        var deleted: [URL] = []
        var waiters: [CheckedContinuation<Void, Never>] = []
        var released = false
    }
    private let state = Mutex(State())
    var asked: [URL] { state.withLock { $0.asked } }
    var deleted: [URL] { state.withLock { $0.deleted } }

    func delete(_ url: URL) async throws {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                state.asked.append(url)
                if state.released { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        try FileManager.default.removeItem(at: url)
        state.withLock { $0.deleted.append(url) }
    }

    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

@Suite(.timeLimit(.minutes(1))) struct WorktreeTrashTests {
    private struct Refused: Error {}

    private func worktreeSession(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> (Session, String) {
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return (session, path)
    }

    private func trashEntries(_ f: ManagerFixture) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: f.paths.worktreeTrashRoot.path)) ?? []
    }

    private func branches(_ f: ManagerFixture, _ name: String) async throws -> String {
        try await Git().run(["branch", "--list", name], in: f.repo)
    }

    private func registeredWorktrees(_ f: ManagerFixture) async throws -> String {
        try await Git().run(["worktree", "list", "--porcelain"], in: f.repo)
    }

    private func gate(_ f: ManagerFixture) async -> GatedTrashDeleter {
        let deleter = GatedTrashDeleter()
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { try await deleter.delete($0) }))
        return deleter
    }

    private func archive(_ f: ManagerFixture, _ id: SessionID, force: Bool = false) async throws -> Session {
        try await f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: true, force: force))
    }

    @Test func archiveRepliesWhileTheTrashedWorktreeIsStillBeingDeleted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = await gate(f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "temp")

        // Never released before the reply: an archive that waited for the deletion would hang here.
        let archived = try await archive(f, session.id)
        #expect(archived.status == .archived)
        #expect(await f.store.session(session.id)?.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(trashEntries(f).count == 1)
        #expect(deleter.deleted.isEmpty)

        deleter.release()
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(trashEntries(f).isEmpty)
        #expect(deleter.deleted.count == 1)
    }

    @Test func backgroundCleanupPrunesAndDeletesTheOwnedMergedBranch() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "temp")

        _ = try await archive(f, session.id)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(try await branches(f, "temp").isEmpty)
        #expect(try await registeredWorktrees(f).contains("/temp") == false)
        #expect(trashEntries(f).isEmpty)
        #expect(cleaner.cleaned == [URL(fileURLWithPath: path).canonicalized.path], "artifacts are keyed by the original path")
    }

    @Test func aBranchThatIsNotOursIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await GitFixture.git(["branch", "theirs"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "theirs", workspace: .existingBranch(name: "theirs"))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected a worktree"); return }

        _ = try await archive(f, session.id)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await branches(f, "theirs").contains("theirs"))
        #expect(try await registeredWorktrees(f).contains(path) == false)
    }

    @Test func aFailedRenameFallsBackToSynchronousRemoval() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, move: { _, _ in throw POSIXError(.EXDEV) }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "temp")

        let archived = try await archive(f, session.id)
        // Removed, pruned and the branch deleted before the reply, as before #606.
        #expect(archived.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await branches(f, "temp").isEmpty)
        #expect(try await registeredWorktrees(f).contains("/temp") == false)
        #expect(trashEntries(f).isEmpty)
    }

    @Test func aLockedWorktreeIsNeverTrashedAndGitStillRefusesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "locked")
        try await Git().run(["worktree", "lock", path], in: f.repo)

        let error = await #expect(throws: ProtocolError.self) { try await archive(f, session.id) }
        #expect(error?.code == .gitFailed)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(trashEntries(f).isEmpty)
        #expect(await f.store.session(session.id)?.status != .archived)
    }

    @Test func aFailedBackgroundStepKeepsTheArchiveAndWarns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { _ in throw Refused() }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, _) = try await worktreeSession(f, project, "temp")

        _ = try await archive(f, session.id)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(await f.store.session(session.id)?.status == .archived)
        #expect(trashEntries(f).count == 1)
        let agentID = try #require(session.agents.first?.id)
        let warnings = f.agents.hub.conversation(agentID).items.compactMap { item -> AgentNotice? in
            if case let .notice(notice) = item, notice.level == .warning { return notice }
            return nil
        }
        #expect(warnings.count == 1)
        #expect(warnings.first?.text.contains("temp") == true)
        #expect(warnings.first?.text.contains(f.paths.worktreeTrashRoot.path) == true)
    }

    @Test func cleanupsOfAProjectRunInOrderAndAFailedPruneIsReported() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = await gate(f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let (first, _) = try await worktreeSession(f, project, "first")
        let (second, _) = try await worktreeSession(f, project, "second")
        _ = try await archive(f, first.id)
        _ = try await archive(f, second.id)
        #expect(await waitFor { deleter.asked.count == 1 })
        // The second cleanup waits behind the first (held at its deletion); the repository goes before it runs.
        try FileManager.default.moveItem(at: f.repo, to: f.temp.url.appending(path: "moved"))
        deleter.release()
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(deleter.deleted.count == 2)
        let agentID = try #require(second.agents.first?.id)
        let warning = f.agents.hub.conversation(agentID).items.compactMap { item -> AgentNotice? in
            if case let .notice(notice) = item, notice.level == .warning { return notice }
            return nil
        }.first
        #expect(warning?.text.contains("git still lists the worktree") == true)
        #expect(warning?.text.contains("branch second was kept") == true)
    }

    @Test func startupSweepGoesOnPastFailures() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { _ in throw Refused() }))
        _ = try await f.manager.addProject(path: f.repo.path)
        try FileManager.default.createDirectory(at: f.paths.worktreeTrashRoot.appending(path: "a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f.paths.worktreeTrashRoot.appending(path: "b"), withIntermediateDirectories: true)
        // Prune fails (the repository is gone), each deletion fails: logged, nothing thrown, every entry tried.
        try FileManager.default.removeItem(at: f.repo)
        await f.manager.sweepWorktreeTrash()
        #expect(trashEntries(f).sorted() == ["a", "b"])
    }

    @Test func startupSweepDeletesLeftoversAndPrunes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "temp")
        // A daemon that stopped right after trashing: the folder sits in the trash, git still lists the worktree.
        try FileManager.default.createDirectory(at: f.paths.worktreeTrashRoot, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: path, toPath: f.paths.worktreeTrashRoot.appending(path: "left-over").path)
        #expect(try await registeredWorktrees(f).contains("/temp"))

        await f.manager.sweepWorktreeTrash()
        #expect(trashEntries(f).isEmpty)
        #expect(try await registeredWorktrees(f).contains("/temp") == false)
    }

    @Test func startingTheSweepTakesOnlyWhatIsInTheTrashThen() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = await gate(f)
        let trash = f.paths.worktreeTrashRoot
        try FileManager.default.createDirectory(at: trash.appending(path: "old"), withIntermediateDirectories: true)
        await f.manager.startWorktreeTrashSweep()
        // Trashed after the start (a new archive's): not the sweep's.
        try FileManager.default.createDirectory(at: trash.appending(path: "new"), withIntermediateDirectories: true)
        deleter.release()
        #expect(await waitFor { deleter.deleted.count == 1 })
        #expect(deleter.asked.map(\.lastPathComponent) == ["old"])
        #expect(trashEntries(f) == ["new"])
    }

    @Test func theRealMoveReportsRenameFailuresInsteadOfCopying() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let trash = WorktreeTrash(root: temp.url.appending(path: "trash", directoryHint: .isDirectory))
        let missing = temp.url.appending(path: "missing", directoryHint: .isDirectory)
        #expect(throws: POSIXError(.ENOENT)) { try trash.trash(missing, label: "a/b") }
        let folder = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let moved = try trash.trash(folder, label: "a/b")
        #expect(moved.lastPathComponent.hasPrefix("a-b-"))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(trash.leftovers().map(\.lastPathComponent) == [moved.lastPathComponent])
    }

    @Test func startupSweepWithoutATrashFolderDoesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        await f.manager.startWorktreeTrashSweep()
        await f.manager.sweepWorktreeTrash()
        #expect(!FileManager.default.fileExists(atPath: f.paths.worktreeTrashRoot.path))
    }

    @Test func removeProjectTrashesCleanWorktreesWithoutWaitingForTheDeletion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = await gate(f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "temp")

        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(trashEntries(f).count == 1)

        deleter.release()
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(trashEntries(f).isEmpty)
        #expect(try await branches(f, "temp").isEmpty)
        #expect(try await registeredWorktrees(f).contains("/temp") == false)
    }

    @Test func removeProjectWaitsForAnArchivesPendingCleanup() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = await gate(f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, _) = try await worktreeSession(f, project, "temp")
        _ = try await archive(f, session.id)

        await f.manager.setBeforeWorktreeCleanupWaitForTesting { deleter.release() }
        let deletedAtCommit = Mutex<Int?>(nil)
        await f.manager.setBeforeProjectCommitForTesting { deletedAtCommit.withLock { $0 = deleter.deleted.count } }
        _ = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(deletedAtCommit.withLock { $0 } == 1, "the archive's cleanup finished before the removal went on")
    }
}
