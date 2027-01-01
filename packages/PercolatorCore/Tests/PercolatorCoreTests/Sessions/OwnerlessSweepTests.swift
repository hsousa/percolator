import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Holds every ownerless sweep until released; counts them.
final class HeldSweepCleaner: WorktreeArtifactCleaning {
    private struct State {
        var started = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
        var released = false
    }
    private let state = Mutex(State())
    var started: Int { state.withLock { $0.started } }

    func clean(worktree: String) async {}

    func sweepOwnerless(roots: [String]) async {
        // Released on cancellation too: a test past its time limit ends instead of hanging here.
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state -> Bool in
                    state.started += 1
                    if state.released { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            release()
        }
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

@Suite(.timeLimit(.minutes(1))) struct OwnerlessSweepTests {
    private struct Refused: Error {}

    private func worktreeSession(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> Session {
        try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
    }

    private func archive(_ f: ManagerFixture, _ id: SessionID) async throws {
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: true, force: false))
    }

    private func trashEntries(_ f: ManagerFixture) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: f.paths.worktreeTrashRoot.path)) ?? []).sorted()
    }

    private func remnant(_ f: ManagerFixture, _ name: String) throws {
        try FileManager.default.createDirectory(at: f.paths.worktreeTrashRoot.appending(path: name), withIntermediateDirectories: true)
    }

    @Test func aRemnantIsDeletedButATrashedWorktreeWithACleanupInFlightIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = GatedTrashDeleter()
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { try await deleter.delete($0) }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await worktreeSession(f, project, "temp")
        try await archive(f, session.id)
        // The archive's cleanup is held at its deletion: its trash entry is owned.
        #expect(await waitFor { deleter.asked.count == 1 })
        let owned = try #require(deleter.asked.first?.lastPathComponent)
        try remnant(f, "stale")

        let sweep = Task { await f.manager.sweepOwnerless() }
        #expect(await waitFor { deleter.asked.count == 2 })
        deleter.release()
        await untilCancelled(sweep)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(deleter.asked.map(\.lastPathComponent) == [owned, "stale"], "the owned entry was asked for once, by its cleanup")
        #expect(trashEntries(f).isEmpty)
    }

    @Test func aFailedCleanupDeletionLeavesARemnantTheNextSweepTakes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { _ in throw Refused() }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await worktreeSession(f, project, "temp")
        try await archive(f, session.id)
        await f.manager.waitForWorktreeCleanups(project.id)
        await f.manager.waitForOwnerlessSweeps()
        #expect(trashEntries(f).count == 1)

        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot))
        await f.manager.sweepOwnerless()
        #expect(trashEntries(f).isEmpty)
    }

    @Test func theStartupSweepsLeftoversAreNotTakenTwice() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = GatedTrashDeleter()
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { try await deleter.delete($0) }))
        try remnant(f, "old")
        await f.manager.startWorktreeTrashSweep()
        #expect(await waitFor { deleter.asked.count == 1 })
        try remnant(f, "stale")

        let sweep = Task { await f.manager.sweepOwnerless() }
        #expect(await waitFor { deleter.asked.count == 2 })
        deleter.release()
        await untilCancelled(sweep)
        #expect(await waitFor { deleter.deleted.count == 2 })
        #expect(deleter.asked.map(\.lastPathComponent) == ["old", "stale"])
        #expect(trashEntries(f).isEmpty)
    }

    @Test func anArchiveSweepsWithPercolatorsRoots() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await worktreeSession(f, project, "temp")
        try await archive(f, session.id)
        await f.manager.waitForWorktreeCleanups(project.id)
        await f.manager.waitForOwnerlessSweeps()

        let roots = try #require(cleaner.sweptRoots.last)
        let config = await f.manager.configs.config(for: project)
        let worktreeFolder = try config.worktreeDirectory(projectName: project.folderLabel, paths: f.paths).path
        #expect(roots.contains(f.paths.worktreesRoot.path))
        #expect(roots.contains(f.paths.worktreeTrashRoot.path))
        #expect(roots.contains(worktreeFolder))
        #expect(!roots.contains(project.path), "a live checkout owns what's in it")
        #expect(roots.count == Set(roots).count)
    }

    @Test func theSweepWaitsForTheArchivesOwnCleanup() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let deleter = GatedTrashDeleter()
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { try await deleter.delete($0) }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await worktreeSession(f, project, "temp")
        try await archive(f, session.id)
        #expect(await waitFor { deleter.asked.count == 1 })
        #expect(await staysFalse(for: .milliseconds(300)) { !cleaner.sweptRoots.isEmpty })
        deleter.release()
        await untilCancelled { await f.manager.waitForOwnerlessSweeps() }
        #expect(cleaner.sweptRoots.count == 1)
        #expect(cleaner.cleaned.count == 1, "the archive's own clean ran first")
    }

    @Test func aPrunePassSweepsOnceForAllProjects() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        let other = try await GitFixture.makeRepository(in: f.temp.url, name: "other")
        _ = try await f.manager.addProject(path: other.path)
        await f.manager.pruneWorktreePools()
        await f.manager.waitForOwnerlessSweeps()
        #expect(cleaner.sweptRoots.count == 1)
    }

    @Test func anOwnedWorktreeUnderAnEarlierFolderKeepsItsFolderARoot() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let earlier = f.temp.url.appending(path: "earlier").canonicalized.path
        try setWorktreeDirectory(f, earlier)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await worktreeSession(f, project, "temp")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        try setWorktreeDirectory(f, f.temp.url.appending(path: "later").path)
        // Adopted, not owned: its parent holds other tools' checkouts.
        let adopted = f.temp.url.appending(path: "code/adopted", directoryHint: .isDirectory)
        _ = try await GitFixture.git(["worktree", "add", "-b", "adopted", adopted.path], in: f.repo)
        _ = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "adopted", workspace: .existingWorktree(path: adopted.path))
        )

        await f.manager.sweepOwnerless()
        let roots = try #require(cleaner.sweptRoots.last)
        #expect(roots.contains(earlier))
        #expect(!roots.contains(adopted.deletingLastPathComponent().canonicalized.path))
        #expect(!roots.contains(adopted.deletingLastPathComponent().path))
    }

    /// Global config: `worktrees.directory` is trusted there.
    private func setWorktreeDirectory(_ f: ManagerFixture, _ directory: String) throws {
        var global = (try? JSONSerialization.jsonObject(with: Data(contentsOf: f.paths.configFile)) as? [String: Any]) ?? [:]
        global["worktrees"] = ["directory": directory]
        try JSONSerialization.data(withJSONObject: global).write(to: f.paths.configFile)
    }

    @Test func aConfiguredWorktreeFolderIsARootAndARefusedOneIsNot() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let custom = f.temp.url.appending(path: "custom").path
        try setWorktreeDirectory(f, custom)
        await f.manager.sweepOwnerless()
        #expect(cleaner.sweptRoots.last?.contains(custom) == true)

        // Inside a hidden home folder: refused (#526), never held a worktree, never a root.
        let refused = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".percolator-ownerless-\(UUID().uuidString)").path
        try setWorktreeDirectory(f, refused)
        await f.manager.sweepOwnerless()
        let roots = try #require(cleaner.sweptRoots.last)
        #expect(!roots.contains(refused))
        #expect(!roots.contains(custom))
        #expect(!roots.contains(project.path))
    }

    @Test func aProjectThatIsNotGitAddsNoRoot() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let plain = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: plain.path)
        await f.manager.sweepOwnerless()
        let roots = try #require(cleaner.sweptRoots.last)
        #expect(!roots.contains(project.path))
        #expect(roots == [
            f.paths.worktreesRoot.path, f.paths.worktreeTrashRoot.path, f.paths.mergeQueueRoot.path, f.paths.setupTestsRoot.path,
        ])
    }

    @Test func requestsWhileASweepRunsCoalesceIntoOne() async throws {
        let cleaner = HeldSweepCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        await f.manager.scheduleOwnerlessSweep()
        #expect(await waitFor { cleaner.started == 1 })
        await f.manager.scheduleOwnerlessSweep()
        await f.manager.scheduleOwnerlessSweep()
        await f.manager.scheduleOwnerlessSweep()
        cleaner.release()
        await f.manager.waitForOwnerlessSweeps()
        #expect(cleaner.started == 2)
    }
}
