import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

final class RecordingCleaner: WorktreeArtifactCleaning {
    private let paths = Mutex<[String]>([])
    private let sweeps = Mutex<[[String]]>([])
    var cleaned: [String] { paths.withLock { $0 } }
    /// The roots of each ownerless sweep (#802).
    var sweptRoots: [[String]] { sweeps.withLock { $0 } }
    func clean(worktree: String) async { paths.withLock { $0.append(worktree) } }
    func sweepOwnerless(roots: [String]) async { sweeps.withLock { $0.append(roots) } }
}

/// Never finishes until `release()`.
final class HangingCleaner: WorktreeArtifactCleaning {
    private struct State {
        var started = 0
        var waiter: CheckedContinuation<Void, Never>?
        var released = false
    }
    private let state = Mutex(State())
    var started: Int { state.withLock { $0.started } }

    func clean(worktree: String) async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                state.started += 1
                if state.released { return true }
                state.waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func sweepOwnerless(roots: [String]) async {}

    func release() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}

@Suite(.timeLimit(.minutes(1))) struct ArchiveCleanupTests {
    private func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
        await waitFor(condition)
    }

    private func worktreeSession(_ f: ManagerFixture, name: String = "wt") async throws -> (Session, String) {
        let project = try #require(await f.store.projects.first)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw ProtocolError(code: .internalError, message: "no worktree") }
        return (session, URL(fileURLWithPath: path).canonicalized.path)
    }

    private func archive(_ f: ManagerFixture, _ id: SessionID, removeWorktree: Bool = true, force: Bool = false) async throws -> Session {
        try await f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: removeWorktree, force: force))
    }

    @Test func removingAnOwnedWorktreeCleansItOnce() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f)
        _ = try await archive(f, session.id)
        #expect(await eventually { cleaner.cleaned == [path] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(cleaner.cleaned == [path])
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAProjectCleansTheWorktreesItRemovedButNotTheOnesItKept() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, removed) = try await worktreeSession(f, name: "gone")
        let (_, kept) = try await worktreeSession(f, name: "dirty")
        try "wip\n".write(toFile: kept + "/wip.txt", atomically: true, encoding: .utf8)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.count == 1)
        #expect(await eventually { cleaner.cleaned == [removed] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(cleaner.cleaned == [removed])
    }

    @Test func otherArchivesNeverClean() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let root = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "extra", workspace: .root)).session
        _ = try await archive(f, root.id)

        let (kept, _) = try await worktreeSession(f, name: "kept")
        _ = try await archive(f, kept.id, removeWorktree: false)

        let (borrowed, _) = try await worktreeSession(f, name: "borrowed")
        _ = try await f.store.updateSession(borrowed.id) {
            if case let .worktree(path, branch, base, _) = $0.workspace {
                $0.workspace = .worktree(path: path, branch: branch, baseRef: base, owned: false)
            }
        }
        _ = try await archive(f, borrowed.id)

        let (dirty, path) = try await worktreeSession(f, name: "dirty")
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        await #expect(throws: ProtocolError.self) { try await archive(f, dirty.id) }

        try await Task.sleep(for: .milliseconds(200))
        #expect(cleaner.cleaned.isEmpty)
    }

    @Test func aHangingCleanerDoesNotDelayTheArchive() async throws {
        let cleaner = HangingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        let (session, _) = try await worktreeSession(f)
        let archived = try await archive(f, session.id)
        #expect(archived.status == .archived)
        #expect(await eventually { cleaner.started == 1 })
        cleaner.release()
    }

    @Test func aForcedArchiveOfADirtyWorktreeCleans() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f)
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        _ = try await archive(f, session.id, force: true)
        #expect(await eventually { cleaner.cleaned == [path] })
    }

    /// A held ref lock makes the branch delete (after the worktree is gone) fail.
    private func lockBranchAfterStop(_ f: ManagerFixture, _ project: Project, _ session: Session) async throws {
        guard case let .worktree(_, branch?, _, _) = session.workspace else { throw ProtocolError(code: .internalError, message: "no branch") }
        let lock = URL(fileURLWithPath: project.path).appending(path: ".git/refs/heads/\(branch).lock")
        await f.manager.setAfterStopForTesting {
            try? FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: lock.path, contents: Data())
        }
    }

    @Test func aLaterStepFailingInPlaceStillCleansTheRemovedWorktree() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        // No trash: removed in place, the old synchronous way, where a failed branch delete fails the archive.
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, move: { _, _ in throw POSIXError(.EXDEV) }))
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f)
        try await lockBranchAfterStop(f, project, session)
        await #expect(throws: ProtocolError.self) { try await archive(f, session.id) }
        #expect(await f.store.session(session.id)?.status != .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(await eventually { cleaner.cleaned == [path] })
    }

    @Test func aFailedBackgroundBranchDeleteKeepsTheArchiveCleansAndWarns() async throws {
        let cleaner = RecordingCleaner()
        let f = try await ManagerFixture.make(cleaner: cleaner)
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f)
        guard case let .worktree(_, branch?, _, _) = session.workspace else { throw ProtocolError(code: .internalError, message: "no branch") }
        try await lockBranchAfterStop(f, project, session)
        #expect(try await archive(f, session.id).status == .archived)
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(await f.store.session(session.id)?.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(cleaner.cleaned == [path])
        #expect(try await f.manager.worktrees.branchExists(repository: f.repo, branch: branch))
        let agentID = try #require(session.agents.first?.id)
        let warning = f.agents.hub.conversation(agentID).items.compactMap { item -> AgentNotice? in
            if case let .notice(notice) = item, notice.level == .warning { return notice }
            return nil
        }.first
        #expect(warning?.text.contains("branch \(branch) was kept") == true)
    }
}
