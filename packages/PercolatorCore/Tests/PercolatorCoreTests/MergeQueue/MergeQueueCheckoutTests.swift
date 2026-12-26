import Foundation
import PercolatorProtocol
import PercolatorStore
import Testing
@testable import PercolatorCore

/// The merge queue's worktree among the daemon's other folders (disk, idle removal, low space, project removal) and its
/// stored rows (#1590).
@Suite(.timeLimit(.minutes(1))) struct MergeQueueCheckoutTests {
    private func landed(_ rig: MergeQueueRig) async throws -> (MergeQueue, String) {
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        return (queue, try #require(try await queue.snapshot(rig.project.id).record.checkout))
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    // MARK: Worktree

    @Test func aWeekWithoutUseRemovesTheWorktreeAndTheNextLandingMakesOne() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        rig.date.value += MergeQueue.idleLimit - 1
        await rig.f.manager.pruneWorktreePools()
        #expect(exists(path))
        rig.date.value += 1
        await rig.f.manager.pruneWorktreePools()
        await rig.f.manager.waitForWorktreeCleanups(rig.project.id)
        #expect(!exists(path))
        #expect(try await queue.snapshot(rig.project.id).record.checkout == nil)
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(try await queue.snapshot(rig.project.id).record.checkout != path, "a removed path's cleanup may still run")
    }

    @Test func diskUsageShowsItAndReclaimDeletesItOnlyWhenIdle() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        let manager = rig.f.manager
        func slot() async throws -> DiskCheckout? {
            await manager.diskCheckouts(rig.project).first { $0.path == path }
        }
        func reclaim() async throws -> DiskReclaimResult {
            try await manager.diskReclaim(
                DiskReclaimParams(projectID: rig.project.id, dryRun: false, items: [DiskReclaimItem(kind: .freeSlot, path: path)]))
        }
        #expect(try await slot()?.slot == .free)
        let candidates = try await manager.diskReclaim(DiskReclaimParams(projectID: rig.project.id, dryRun: true))
        #expect(candidates.entries.contains { $0.item == DiskReclaimItem(kind: .freeSlot, path: path) })

        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .beforePush, reached, gate: gate)
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("b").id))
        #expect(await waitFor { reached.value })
        #expect(try await slot()?.slot == .held)
        #expect(try await reclaim().entries.first?.outcome != .removed)
        #expect(exists(path))
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)

        #expect(try await reclaim().entries.first?.outcome == .removed)
        #expect(!exists(path))
    }

    @Test func lowSpaceTrashesAnIdleOne() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        let config = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        try config.replacingOccurrences(of: #"{"lowSpace": 0}"#, with: #"{"lowSpace": 100}"#)
            .write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
        let volumes = FakeVolumes()
        volumes.setFree(95)
        volumes.track(path)
        await rig.f.manager.setVolumeSpaceForTesting(volumes)
        await rig.f.manager.checkLowSpace()
        #expect(!exists(path))
        #expect(try await queue.snapshot(rig.project.id).record.checkout == nil)
    }

    @Test func itIsAmongTheCheckoutsTheRulesApplyToAndItsFolderAmongTheOwnedRoots() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        #expect(await rig.f.manager.ownerlessRoots().contains(rig.f.paths.mergeQueueRoot.path))
        try GitFixture.write("results/\n", to: ".git/info/exclude", in: rig.f.repo)
        try GitFixture.write(#"{"disk": {"disposable": [{"glob": "results/*", "olderThanDays": 7}]}}"#, to: ".percolator.json", in: rig.f.repo)
        let folder = path + "/results/old"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: folder)
        await rig.f.manager.setTicketWorktrees { [] }
        await rig.f.manager.scheduleDisposableSweep(rig.project.id)
        await rig.f.manager.waitForDisposableSweeps(rig.project.id)
        #expect(!exists(folder))
        #expect(try await queue.snapshot(rig.project.id).record.checkout == path)
    }

    @Test func aLinkedWorktreeIsOnlyTheRepositorysOwn() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let git = WorktreeService()
        #expect(try await git.isLinkedWorktree(rig.checkout(session), repository: rig.f.repo))
        #expect(try await !git.isLinkedWorktree(rig.f.repo, repository: rig.f.repo), "the main checkout is never reset")
        #expect(try await !git.isLinkedWorktree(rig.other, repository: rig.f.repo))
        let inside = rig.f.repo.appending(path: "inside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(try await !git.isLinkedWorktree(inside, repository: rig.f.repo))
    }

    /// A row naming a folder outside the queue's own never gets that folder reset.
    @Test func aStoredPathOutsideTheQueuesFolderIsNotUsed() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let victim = try await rig.session("victim")
        try GitFixture.write("unsaved\n", to: "victim.txt", in: rig.checkout(victim))
        let store = MergeQueueStore(database: try testDatabase(in: rig.f.paths.root))
        try store.save(rig.project.id, record: MergeQueueRecord(checkout: rig.checkout(victim).canonicalized.path), entries: [])
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        #expect(try String(contentsOf: rig.checkout(victim).appending(path: "victim.txt"), encoding: .utf8) == "unsaved\n")
    }

    // MARK: Moving a landed session

    @Test func aMoveCutShortIsFinishedAndOtherWorkIsLeftAlone() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let checkout = rig.checkout(session)
        let submitted = try await rig.revision("HEAD", in: checkout)
        try await rig.moveMain(["m.txt": "m\n"])
        try await GitFixture.git(["fetch", "--quiet"], in: rig.f.repo)
        let landed = try await rig.revision("origin/main", in: rig.f.repo)
        let git = WorktreeService()
        // The ref moved, the files didn't: a daemon ended in between.
        try await GitFixture.git(["update-ref", "HEAD", landed], in: checkout)
        #expect(try await git.moveToLanded(checkout, submitted: submitted, landed: landed, repository: rig.f.repo) == .moved)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: checkout).isEmpty)
        // Repeated: nothing to do. Then with changes: they stay.
        #expect(try await git.moveToLanded(checkout, submitted: submitted, landed: landed, repository: rig.f.repo) == .moved)
        try GitFixture.write("mine\n", to: "m.txt", in: checkout)
        #expect(try await git.moveToLanded(checkout, submitted: submitted, landed: landed, repository: rig.f.repo) == .moved)
        #expect(try String(contentsOf: checkout.appending(path: "m.txt"), encoding: .utf8) == "mine\n")
        #expect(try await git.moveToLanded(rig.f.repo, submitted: submitted, landed: landed, repository: rig.f.repo) != .moved)
        #expect(try await rig.isMainUntouched())
    }

    /// Git refuses to touch the files (here: another git holds the index): the branch goes back.
    @Test func aRefusedMovePutsTheBranchBack() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let checkout = rig.checkout(session)
        let submitted = try await rig.revision("HEAD", in: checkout)
        try await rig.moveMain(["m.txt": "m\n"])
        try await GitFixture.git(["fetch", "--quiet"], in: rig.f.repo)
        let lock = try await GitFixture.git(["rev-parse", "--git-path", "index.lock"], in: checkout).trimmingCharacters(in: .newlines)
        try Data().write(to: URL(fileURLWithPath: lock, relativeTo: checkout))
        let move = try await WorktreeService().moveToLanded(
            checkout, submitted: submitted, landed: try await rig.revision("origin/main", in: rig.f.repo), repository: rig.f.repo)
        #expect(move == .kept("the checkout's files changed"))
        #expect(try await rig.revision("work-a", in: checkout) == submitted)
    }

    /// Ignored files aren't uncommitted changes, and git overwrites them: the session stays where it is instead.
    @Test(arguments: ["m.txt", "m.txt/inner", "n"]) func anIgnoredFileInTheWayKeepsTheSessionWhereItIs(_ mine: String) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let checkout = rig.checkout(session)
        try GitFixture.write("m.txt\nn\n", to: ".git/info/exclude", in: rig.f.repo)
        let submitted = try await rig.revision("HEAD", in: checkout)
        try await GitFixture.git(["checkout", "--quiet", "-b", "landed"], in: rig.other)
        for (name, text) in ["m.txt": "theirs\n", "n/file": "theirs\n"] { try GitFixture.write(text, to: name, in: rig.other) }
        try await GitFixture.commitAll("landed", in: rig.other)
        let landed = try await rig.revision("HEAD", in: rig.other)
        try await GitFixture.git(["fetch", "--quiet", rig.other.path, "landed"], in: rig.f.repo)
        try GitFixture.write("mine\n", to: mine, in: checkout)
        let move = try await WorktreeService().moveToLanded(checkout, submitted: submitted, landed: landed, repository: rig.f.repo)
        #expect(move != .moved)
        #expect(try await rig.revision("HEAD", in: checkout) == submitted)
        #expect(try String(contentsOf: checkout.appending(path: mine), encoding: .utf8) == "mine\n")
    }

    /// Tracked files the landed commit renames in case, or turns from a file into a folder and back, are git's to replace.
    @Test func trackedFilesThatChangeShapeMove() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a", ["name.txt": "1\n", "file": "1\n", "folder/x": "1\n"])
        let checkout = rig.checkout(session)
        let submitted = try await rig.revision("HEAD", in: checkout)
        try await GitFixture.git(["fetch", "--quiet", checkout.path, "HEAD:landed"], in: rig.other)
        try await GitFixture.git(["checkout", "--quiet", "landed"], in: rig.other)
        try await GitFixture.git(["mv", "name.txt", "Name.txt"], in: rig.other)
        try await GitFixture.git(["rm", "--quiet", "file", "folder/x"], in: rig.other)
        for name in ["file/x", "folder"] { try GitFixture.write("2\n", to: name, in: rig.other) }
        try await GitFixture.commitAll("landed", in: rig.other)
        let landed = try await rig.revision("HEAD", in: rig.other)
        try await GitFixture.git(["fetch", "--quiet", rig.other.path, "landed"], in: rig.f.repo)
        #expect(try await WorktreeService().moveToLanded(checkout, submitted: submitted, landed: landed, repository: rig.f.repo) == .moved)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: checkout).isEmpty)
        #expect(try String(contentsOf: checkout.appending(path: "file/x"), encoding: .utf8) == "2\n")
    }

    // MARK: Project removal

    @Test func removingTheProjectStopsTheQueueAndDeletesItsFolders() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        rig.approve("touch '\(rig.temp.path)/started'; sleep 600")
        let before = try await rig.tip()
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("b").id))
        #expect(await waitFor { rig.exists("started") })
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: true, force: true)
        #expect(!exists(path))
        #expect(!exists(await queue.folder(rig.project.id).path))
        #expect(try await rig.tip() == before)
        #expect(try await rig.keptRefs().isEmpty)
        let rows = try testDatabase(in: rig.f.paths.root).read { try $0.mergeQueueEntries(projectID: rig.project.id.description) }
        #expect(rows.isEmpty)
        #expect(try await rig.isMainUntouched())
    }

    /// The removal holds the session's guard while it waits for the push; the landing must not wait for that guard.
    @Test func removingTheProjectDuringAPushWaitsForThePushOnly() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("touch '\(rig.temp.path)/pushing'; while [ ! -e '\(rig.temp.path)/go' ]; do sleep 0.05; done")
        let queue = try await rig.queue()
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { rig.exists("pushing") })
        let manager = rig.f.manager, id = rig.project.id
        let removal = Task { try await manager.removeProject(id, removeWorktrees: true, force: true) }
        #expect(await waitFor { await queue.isRemoving(id) })
        try rig.touch("go")
        _ = try await removal.value
        #expect(try await rig.log() == ["a", "init"])
        #expect(rig.probe.landed.map(\.movedCheckout) == [false])
        #expect(await rig.f.store.project(id) == nil)
        #expect(try await rig.keptRefs().isEmpty)
    }

    /// Beside a removal of the idle worktree, the project's removal still stops the queue for good.
    @Test func removingTheProjectBesideAReclaimStartsNoRun() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        let before = try await rig.tip()
        let session = try await rig.session("b")
        let link = queue.link, id = rig.project.id
        async let reclaimed = link.remove(id, .ifIdle)
        async let removed = link.remove(id, .withProject)
        _ = await (reclaimed, removed)
        #expect(!exists(path))
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
        #expect(try await rig.tip() == before)
        // The removal failed after all: the queue takes work again.
        await link.projectRemoval(id, false)
        #expect(try await queue.land(session).state == .landed)
    }

    @Test func aLockedWorktreeStaysAndOneDeletedByHandIsForgotten() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        try await GitFixture.git(["worktree", "lock", path], in: rig.f.repo)
        #expect(await !queue.link.remove(rig.project.id, .ifIdle))
        #expect(exists(path))
        try await GitFixture.git(["worktree", "unlock", path], in: rig.f.repo)
        try FileManager.default.removeItem(atPath: path)
        #expect(await queue.link.remove(rig.project.id, .ifIdle))
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
    }

    @Test func aWorktreeLeftWithoutItsRowIsTrashed() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (first, path) = try await landed(rig)
        await first.stop()
        try MergeQueueStore(database: try testDatabase(in: rig.f.paths.root)).save(rig.project.id, record: MergeQueueRecord(), entries: [])
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(!exists(path))
        #expect(MergeQueue.checkouts(in: rig.f.paths.mergeQueueRoot, of: rig.project.id).count == 1)
    }

    /// Its build caches stay warm; without its row it is still known as the queue's.
    @Test(arguments: [true, false]) func aWorktreeFromBeforeThePtrNameIsKeptUntilReplaced(hasRow: Bool) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (first, path) = try await landed(rig)
        await first.stop()
        let old = URL(fileURLWithPath: path).deletingLastPathComponent().appending(path: "queue").path
        try await GitFixture.git(["worktree", "move", path, old], in: rig.f.repo)
        var record = MergeQueueRecord()
        record.checkout = hasRow ? old : nil
        try MergeQueueStore(database: try testDatabase(in: rig.f.paths.root)).save(rig.project.id, record: record, entries: [])
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(try await queue.snapshot(rig.project.id).record.checkout == (hasRow ? old : path))
        #expect(exists(old) == hasRow && exists(path) != hasRow)
    }

    @Test func nobodyCanWorkInTheQueuesWorktree() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, path) = try await landed(rig)
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.createSession(
                SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .existingWorktree(path: path)))
        }
        // A project added there anyway keeps its files; the queue moves on to another folder.
        _ = try await rig.f.manager.addProject(path: path)
        try GitFixture.write("mine\n", to: "mine.txt", in: URL(fileURLWithPath: path, isDirectory: true))
        #expect(await !queue.link.remove(rig.project.id, .ifIdle))
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(exists(path + "/mine.txt"))
    }

    /// Simulators made for the queue's checks follow the project's `simulators.services` like a session's.
    @Test func simulatorServicesKnowTheQueuesWorktree() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (_, path) = try await landed(rig)
        #expect(await Daemon.checkouts(of: rig.project.id, store: rig.f.store, mergeQueues: rig.f.paths.mergeQueueRoot).contains(path))
        let settings = Daemon.serviceSettings(store: rig.f.store, loader: ConfigLoader(paths: rig.f.paths), entitlements: SimulatorEntitlements())
        #expect(await settings(path, .known) != nil)
        #expect(await settings(rig.other.path, .known) == nil)
    }

    // MARK: Rows

    private static let commit = String(repeating: "a", count: 40)

    private func entry(_ rig: MergeQueueRig, _ id: String, state: MergeQueueState = .landed, at offset: Double = 0) -> MergeQueueEntry {
        MergeQueueEntry(
            id: id, projectID: rig.project.id, sessionID: SessionID(host: ManagerFixture.host, local: "s-\(id)"), commit: Self.commit, verified: false,
            position: 0, state: state, submittedAt: ManagerFixture.now, finishedAt: ManagerFixture.now.addingTimeInterval(offset))
    }

    @Test func rowsRoundTripAndHostileOnesAreSkippedAndKept() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let database = try testDatabase(in: rig.f.paths.root)
        let store = MergeQueueStore(database: database)
        let good = entry(rig, "good")
        var evilCommit = entry(rig, "evil-commit"), evilAttempt = entry(rig, "evil-attempt")
        evilCommit.commit = "--upload-pack=x"
        evilAttempt.attempted = ["main"]
        try store.save(rig.project.id, record: MergeQueueRecord(checksTarget: true), entries: [good, evilCommit, evilAttempt, entry(rig, "../up")])
        let project = rig.project.id.description
        let newer = try #require(String(data: JSONEncoder().encode(good), encoding: .utf8))
        try database.write { tx in
            try tx.upsertMergeQueueEntry(id: "junk", projectID: project, json: Data("junk".utf8))
            try tx.upsertMergeQueueEntry(id: "other-id", projectID: project, json: Data(newer.utf8))
            // Written by a newer daemon: a state this one doesn't know.
            try tx.upsertMergeQueueEntry(
                id: "newer", projectID: project,
                json: Data(newer.replacingOccurrences(of: #""good""#, with: #""newer""#).replacingOccurrences(of: #""landed""#, with: #""batched""#).utf8))
            // And one with a field more, which reads.
            try tx.upsertMergeQueueEntry(
                id: "more", projectID: project,
                json: Data((#"{"future":1,"# + newer.dropFirst()).replacingOccurrences(of: #""good""#, with: #""more""#).utf8))
        }
        let loaded = try store.load(rig.project.id)
        #expect(loaded.record.checksTarget)
        #expect(loaded.entries.map(\.id).sorted() == ["good", "more"])
        #expect(loaded.entries.contains(good))
        #expect(try database.read { try $0.mergeQueueEntries(projectID: project).count } == 8)
    }

    /// An unreadable queue record may hold a pause: that queue stays off, its rows as they are.
    @Test func anUnreadableRecordKeepsTheQueueOff() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let database = try testDatabase(in: rig.f.paths.root)
        let project = rig.project.id.description
        try database.write { try $0.upsertMergeQueue(projectID: project, json: Data("junk".utf8)) }
        let queue = try await rig.queue()
        let session = try await rig.session("a")
        await #expect(throws: (any Error).self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
        #expect(try database.read { try $0.mergeQueue(projectID: project) } == Data("junk".utf8))
        #expect(try await rig.keptRefs().isEmpty)
    }

    /// One transaction: a failed write leaves neither the record nor the entry.
    @Test func aFailedWriteChangesNothing() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let store = MergeQueueStore(database: try testDatabase(in: rig.f.paths.root))
        let unknown = ProjectID(host: ManagerFixture.host, local: "unknown")
        #expect(throws: (any Error).self) { try store.save(unknown, record: MergeQueueRecord(), entries: [entry(rig, "e")]) }
        #expect(try store.load(unknown).entries.isEmpty)
        #expect(throws: (any Error).self) { try MergeQueueStore(database: nil).load(rig.project.id) }
    }

    @Test func onlyTheNewestPastEntriesAndLogsAreKept() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let store = MergeQueueStore(database: try testDatabase(in: rig.f.paths.root))
        try store.save(rig.project.id, record: MergeQueueRecord(), entries: (0 ..< 105).map { entry(rig, "e\($0)", at: Double($0) - 200) })
        let queue = try await rig.queue()
        let logs = await [queue.logs("e104", in: rig.project.id), queue.logs("e5", in: rig.project.id)]
        for folder in logs { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await queue.land(try await rig.session("a"))
        let kept = try store.load(rig.project.id).entries
        #expect(kept.count == MergeQueue.keptEntries)
        #expect(!kept.contains { $0.id == "e5" } && kept.contains { $0.id == "e6" })
        #expect(exists(logs[0].path) && !exists(logs[1].path))
    }
}
