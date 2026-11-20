import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `disk.disposable` on the #606 cleanup chain (#801): which checkouts, which triggers, what skips one.
@Suite(.timeLimit(.minutes(1))) struct DisposableSweepTests {
    static let day: TimeInterval = 86_400
    static let rules = #"{"disk": {"disposable": [{"glob": "results/*", "olderThanDays": 7}]}}"#

    /// A project whose `.gitignore` (committed) ignores `results/`, its `.percolator.json` holding `config`.
    private func project(_ f: ManagerFixture, config: String? = rules) async throws -> Project {
        try GitFixture.write("results/\n", to: ".gitignore", in: f.repo)
        try await GitFixture.git(["add", ".gitignore"], in: f.repo)
        try await GitFixture.git(["commit", "-m", "ignore"], in: f.repo)
        if let config { try GitFixture.write(config, to: ".percolator.json", in: f.repo) }
        return try await f.manager.addProject(path: f.repo.path)
    }

    private func worktree(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> (Session, URL) {
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return (session, URL(fileURLWithPath: path, isDirectory: true))
    }

    /// `results/<name>` in `checkout`, `daysAgo` before the manager's clock.
    private func result(_ name: String, in checkout: URL, daysAgo: Double) throws -> URL {
        let folder = checkout.appending(path: "results/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "payload"))
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-daysAgo * Self.day)], ofItemAtPath: folder.path
        )
        return folder
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func archive(_ f: ManagerFixture, _ id: SessionID) async throws {
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: id, removeWorktree: true, force: false))
    }

    /// The project's cleanups, then its sweeps (which wait for the cleanups queued before them).
    private func settle(_ f: ManagerFixture, _ project: Project) async {
        await f.manager.waitForWorktreeCleanups(project.id)
        await f.manager.waitForDisposableSweeps(project.id)
    }

    /// Holds the sweep inside its ticket read until `open`.
    actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var opened = false
        private(set) var entered = false

        func pass() async {
            entered = true
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    @Test func theSweepRunsAfterTheArchivesCleanup() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let deleter = GatedTrashDeleter()
        await f.manager.setWorktreeTrashForTesting(WorktreeTrash(root: f.paths.worktreeTrashRoot, delete: { try await deleter.delete($0) }))
        let project = try await project(
            f, config: #"{"worktrees": {"reuse": false}, "disk": {"disposable": [{"glob": "results/*", "olderThanDays": 7}]}}"#
        )
        let (doomed, _) = try await worktree(f, project, "doomed")
        let old = try result("old", in: f.repo, daysAgo: 10)

        try await archive(f, doomed.id)
        #expect(await waitFor { !deleter.asked.isEmpty })
        #expect(await staysFalse(for: .milliseconds(300)) { !exists(old) }, "the sweep waits for the trash deletion before it")
        deleter.release()
        await settle(f, project)
        #expect(!exists(old))
    }

    @Test func aRunningSweepNeverHoldsTheCleanupWaiters() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let (doomed, _) = try await worktree(f, project, "doomed")
        let old = try result("old", in: f.repo, daysAgo: 10)
        let gate = Gate()
        await f.manager.setTicketWorktrees { await gate.pass(); return [] }

        try await archive(f, doomed.id)
        #expect(await waitFor { await gate.entered })
        // Unarchive and project removal wait for the cleanups while holding the create slot: a sweep must not hold them.
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(exists(old))
        await gate.open()
        await settle(f, project)
        #expect(!exists(old))
    }

    @Test func anArchiveSweepsTheRootAndEveryLiveCheckout() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let (doomed, _) = try await worktree(f, project, "doomed")
        let (_, live) = try await worktree(f, project, "live")
        let rootOld = try result("old", in: f.repo, daysAgo: 10)
        let rootNew = try result("new", in: f.repo, daysAgo: 1)
        let liveOld = try result("old", in: live, daysAgo: 10)

        try await archive(f, doomed.id)
        await settle(f, project)
        #expect(!exists(rootOld), "the root checkout is covered")
        #expect(exists(rootNew), "retention keeps what is newer than olderThanDays")
        #expect(!exists(liveOld), "a live session's worktree is covered")
        #expect(exists(f.repo.appending(path: "README.md")))
    }

    @Test func aRuleRemovedFromTheConfigDeletesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let (doomed, _) = try await worktree(f, project, "doomed")
        let old = try result("old", in: f.repo, daysAgo: 10)
        try GitFixture.write(#"{"version": 1}"#, to: ".percolator.json", in: f.repo)

        try await archive(f, doomed.id)
        await settle(f, project)
        #expect(exists(old))
    }

    @Test func aCheckoutWithAnXcslotTicketIsSkipped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let (doomed, _) = try await worktree(f, project, "doomed")
        let (_, live) = try await worktree(f, project, "live")
        let rootOld = try result("old", in: f.repo, daysAgo: 10)
        let liveOld = try result("old", in: live, daysAgo: 10)
        // A ticket for a folder inside the root checkout (not its own checkout) holds the root; the live worktree is free.
        let busy = f.repo.appending(path: "Sub").path
        await f.manager.setTicketWorktrees { [TicketPlace(worktree: busy, running: false)] }

        try await archive(f, doomed.id)
        await settle(f, project)
        #expect(exists(rootOld))
        #expect(!exists(liveOld))
    }

    @Test func anUnreadableSlotStoreSkipsTheSweep() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let (doomed, _) = try await worktree(f, project, "doomed")
        let rootOld = try result("old", in: f.repo, daysAgo: 10)
        await f.manager.setTicketWorktrees { nil }

        try await archive(f, doomed.id)
        await settle(f, project)
        #expect(exists(rootOld))
    }

    @Test func aRootSessionArchiveAndASlotPruneSweepToo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await project(f)
        let root = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "side", workspace: .root)).session
        let first = try result("first", in: f.repo, daysAgo: 10)

        try await archive(f, root.id)
        await settle(f, project)
        #expect(!exists(first))

        let second = try result("second", in: f.repo, daysAgo: 10)
        await f.manager.pruneWorktreePools()
        await settle(f, project)
        #expect(!exists(second))
    }

    @Test func aCheckoutBeingCreatedInsideAMatchKeepsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // Worktrees go inside the ignored `results/` (global config: `worktrees.directory` is trusted there).
        // Reuse off: no pool slot is reserved, so only the `.creating` session names the folder.
        var global = (try? JSONSerialization.jsonObject(with: Data(contentsOf: f.paths.configFile)) as? [String: Any]) ?? [:]
        global["worktrees"] = ["directory": "\(f.repo.path)/results/wts", "reuse": false]
        try JSONSerialization.data(withJSONObject: global).write(to: f.paths.configFile)
        let project = try await project(f, config: #"{"disk": {"disposable": [{"glob": "results", "olderThanDays": 1}]}}"#)
        // Checked through its content: git recreates `results/` for the worktree after a sweep that deleted it.
        let old = try result("old", in: f.repo, daysAgo: 10)
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-10 * Self.day)], ofItemAtPath: old.deletingLastPathComponent().path
        )
        let manager = f.manager
        // While the new session is `.creating` and its folder not made yet, a sweep runs.
        await manager.setBeforeWorktreeAddForTesting { _ in await manager.runDisposableSweep(project.id) }

        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "inside", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        #expect(exists(old))
        guard case let .worktree(path, _, _, _) = session.workspace else { Issue.record("expected a worktree"); return }
        #expect(exists(URL(fileURLWithPath: path).appending(path: "README.md")))
    }

    @Test func anotherCheckoutInsideTheRootIsNeverDeletedWithAMatch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // A rule broad enough to match the folder holding a live worktree (`worktrees.directory` inside the repo).
        let project = try await project(
            f, config: #"{"worktrees": {"reuse": false}, "disk": {"disposable": [{"glob": "results", "olderThanDays": 1}]}}"#
        )
        let nested = f.repo.appending(path: "results/wt", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "-b", "nested", nested.path], in: f.repo)
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-10 * Self.day)], ofItemAtPath: nested.deletingLastPathComponent().path
        )
        _ = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "nested", workspace: .existingWorktree(path: nested.path))
        )
        let side = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "side", workspace: .root)).session

        try await archive(f, side.id)
        await settle(f, project)
        #expect(exists(nested.appending(path: "README.md")))
    }
}
