import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

private struct WatchRig {
    let f: ManagerFixture
    let watching: FakeWatching
    let watches: SessionWatches
    let files: FileService
    let diffs: DiffService

    static func make(followingArchives: Bool = false) async throws -> WatchRig {
        let f = try await ManagerFixture.make()
        let watching = FakeWatching()
        let watches = SessionWatches(watching: watching)
        let files = FileService(store: f.store, watches: watches, hub: followingArchives ? f.hub : nil, coalesce: .milliseconds(30))
        let diffs = DiffService(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            watches: watches, debounce: .milliseconds(20)
        )
        return WatchRig(f: f, watching: watching, watches: watches, files: files, diffs: diffs)
    }

    func home() async throws -> SessionID {
        try #require(try await f.manager.addProject(path: f.repo.path).homeSessionID)
    }
}

private func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}

@Suite(.timeLimit(.minutes(1))) struct FileServiceSubscribeTests {
    @Test func changedPathsMapToTheirParentFoldersAndGitInternalsAreDropped() {
        let root = "/w/repo"
        let dirs = FileService.dirs(for: [
            "/w/repo/README.md", "/w/repo/Sources/a.swift", "/w/repo/Sources/new", "/w/repo", "/w/repo/.git/index",
            "/w/repo/sub/.git/HEAD", "/w/repoX/a", "/elsewhere/x", "/w/repo/Docs/",
        ], root: root)
        // The root itself and `Docs/` (a folder event) report their parent; `.git` and paths outside the root are dropped.
        #expect(dirs == ["", "Sources"])
        #expect(FileService.dirs(for: ["/w/repo/a/b/c.txt", "/w/repo/.gitignore"], root: root) == ["a/b", ""])
        #expect(FileService.dirs(for: ["/w/repo/.git"], root: root).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func changesWithinTheWindowArriveAsOneSortedBatch() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        let root = rig.f.repo.path
        rig.watching.fire(["\(root)/Sources/a.swift"])
        rig.watching.fire(["\(root)/README.md", "\(root)/.git/index"])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == FilesChanged(sessionID: session, dirs: ["", "Sources"]))
    }

    @Test(.timeLimit(.minutes(1)))
    func aBatchOfOnlyGitNoiseSendsNothing() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        rig.watching.fire(["\(rig.f.repo.path)/.git/index"])
        try await Task.sleep(for: .milliseconds(150))
        rig.watching.fire(["\(rig.f.repo.path)/a.txt"])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.dirs == [""])
    }

    @Test(.timeLimit(.minutes(1)))
    func tooManyFoldersOverflow() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        rig.watching.fire((0 ... FileService.maxDirsPerBatch).map { "\(rig.f.repo.path)/d\($0)/f" })
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == FilesChanged(sessionID: session, dirs: [], overflow: true))
    }

    /// FSEvents refused the workspace (#253): the poll's rescans reach the subscriber as `overflow` batches (re-list all).
    @Test(.timeLimit(.minutes(1)))
    func aRefusedWatchIsPolledAsOverflowBatches() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let watches = SessionWatches(watching: RefusingWatching(), pollInterval: .milliseconds(30))
        let files = FileService(store: f.store, watches: watches, hub: nil, coalesce: .milliseconds(30))
        let session = try #require(try await f.manager.addProject(path: f.repo.path).homeSessionID)
        let events = try await files.subscribe(session)
        let overflow = FilesChanged(sessionID: session, dirs: [], overflow: true)
        #expect(await firstElements(2, of: events) == [overflow, overflow])
    }

    /// FSEvents coalesced or lost events under some folder (must-scan, dropped, root changed): loaded subfolders may be
    /// stale too, so the batch is an overflow even with a single path.
    @Test(.timeLimit(.minutes(1)))
    func aRescanEventOverflows() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        rig.watching.fire(["\(rig.f.repo.path)/Sources/a.swift"])
        rig.watching.fire(["\(rig.f.repo.path)/Sources"], rescan: true)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == FilesChanged(sessionID: session, dirs: [], overflow: true))
        // The next window is back to folders.
        rig.watching.fire(["\(rig.f.repo.path)/b.txt"])
        #expect(await iterator.next() == FilesChanged(sessionID: session, dirs: [""]))
    }

    @Test(.timeLimit(.minutes(1)))
    func pendingFoldersStopGrowingPastTheLimit() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        // A long window: both bursts land before the batch goes out.
        let files = FileService(store: rig.f.store, watches: rig.watches, coalesce: .seconds(30))
        let events = try await files.subscribe(session)
        defer { withExtendedLifetime(events) {} }
        rig.watching.fire((0 ..< FileService.maxDirsPerBatch).map { "\(rig.f.repo.path)/d\($0)/f" })
        #expect(await pollUntil { await files.pendingCount(session) == FileService.maxDirsPerBatch })
        rig.watching.fire((0 ..< 3_000).map { "\(rig.f.repo.path)/e\($0)/f" })
        #expect(await pollUntil { await files.pendingCount(session) == 0 })
        rig.watching.fire((0 ..< 10).map { "\(rig.f.repo.path)/g\($0)/f" })
        try await Task.sleep(for: .milliseconds(50))
        #expect(await files.pendingCount(session) == 0)
        await files.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func exactlyTheLimitStillListsTheFolders() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        rig.watching.fire((1 ... FileService.maxDirsPerBatch).map { "\(rig.f.repo.path)/d\($0)/f" })
        var iterator = events.makeAsyncIterator()
        let change = await iterator.next()
        #expect(change?.dirs.count == FileService.maxDirsPerBatch)
        #expect(change?.overflow == nil)
    }

    /// A subscriber that stops reading loses batches to its `bufferingNewest(16)` buffer: a drop is followed by an
    /// `overflow` batch, so it re-lists everything instead of missing a change.
    @Test(.timeLimit(.minutes(1)))
    func aDroppedBatchIsFollowedByAnOverflow() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let events = try await rig.files.subscribe(session)
        for index in 1 ... 20 {
            rig.watching.fire(["\(rig.f.repo.path)/d\(index)/f"])
            #expect(await eventually { await rig.files.batchesSent(session) == index })
        }
        var received: [FilesChanged] = []
        var iterator = events.makeAsyncIterator()
        for _ in 0 ..< 16 { if let next = await iterator.next() { received.append(next) } }
        #expect(received.last == FilesChanged(sessionID: session, dirs: [], overflow: true))
        #expect(received.first?.overflow == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func everySubscriberGetsTheBatchAndTheWatchLivesUntilTheLastLeaves() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let first = try await rig.files.subscribe(session)
        let second = try await rig.files.subscribe(session)
        #expect(rig.watching.started == 1)
        rig.watching.fire(["\(rig.f.repo.path)/a.txt"])
        var one = first.makeAsyncIterator()
        var two = second.makeAsyncIterator()
        #expect(await one.next()?.dirs == [""])
        #expect(await two.next()?.dirs == [""])

        let firstTask = Task { for await _ in first {} }
        firstTask.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await rig.files.watchCount() == 1)
        #expect(rig.watching.stopped == 0)
        let secondTask = Task { for await _ in second {} }
        secondTask.cancel()
        #expect(await eventually { await rig.files.watchCount() == 0 })
        #expect(rig.watching.stopped == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func diffAndFilesShareOneStreamThatLivesWhileEitherFollows() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let fileEvents = try await rig.files.subscribe(session)
        let (_, diffEvents) = try await rig.diffs.subscribe(session)
        #expect(rig.watching.started == 1)
        #expect(rig.watches.count == 1)

        let filesTask = Task { for await _ in fileEvents {} }
        filesTask.cancel()
        #expect(await eventually { await rig.files.watchCount() == 0 })
        #expect(rig.watching.stopped == 0)

        let diffTask = Task { for await _ in diffEvents {} }
        diffTask.cancel()
        #expect(await eventually { rig.watching.stopped == 1 })
        #expect(rig.watches.count == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func diffLeavingFirstKeepsFilesStreaming() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home()
        let (_, diffEvents) = try await rig.diffs.subscribe(session)
        let fileEvents = try await rig.files.subscribe(session)
        #expect(rig.watching.started == 1)
        let diffTask = Task { for await _ in diffEvents {} }
        diffTask.cancel()
        #expect(await eventually { await rig.diffs.watchCount() == 0 })
        #expect(rig.watching.stopped == 0)
        rig.watching.fire(["\(rig.f.repo.path)/Sources/x.swift"])
        var iterator = fileEvents.makeAsyncIterator()
        #expect(await iterator.next()?.dirs == ["Sources"])
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingTheSessionEndsTheStreamOnItsNextChange() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        let events = try await rig.files.subscribe(other.id)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: other.id, removeWorktree: false, force: false))
        rig.watching.fire(["\(rig.f.repo.path)/a.txt"])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await rig.files.watchCount() == 0)
        #expect(rig.watching.stopped == 1)
    }

    /// With the hub followed (as the daemon does), archiving ends the stream at once, with no file change needed.
    @Test(.timeLimit(.minutes(1)))
    func followingTheHubArchivingEndsTheStreamPromptly() async throws {
        let rig = try await WatchRig.make(followingArchives: true)
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        let home = try await rig.home()
        let events = try await rig.files.subscribe(other.id)
        let kept = try await rig.files.subscribe(home)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: other.id, removeWorktree: false, force: false))
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await rig.files.watchCount() == 1)
        #expect(rig.watching.stopped == 1)
        // The other session still streams.
        rig.watching.fire(["\(rig.f.repo.path)/a.txt"])
        var keptIterator = kept.makeAsyncIterator()
        #expect(await keptIterator.next()?.dirs == [""])
        await rig.files.shutdown()
    }

    /// #667: a session removed (its create failed) ends its stream like an archive.
    @Test(.timeLimit(.minutes(1)))
    func followingTheHubARemovedSessionEndsTheStreamPromptly() async throws {
        let rig = try await WatchRig.make(followingArchives: true)
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        let events = try await rig.files.subscribe(other.id)
        try await rig.f.store.removeSession(other.id)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await rig.files.watchCount() == 0)
        await rig.files.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeRefusesArchivedAndUnknownSessionsAndShutdownEndsStreams() async throws {
        let rig = try await WatchRig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: other.id, removeWorktree: false, force: false))
        await #expect { _ = try await rig.files.subscribe(other.id) } throws: { ($0 as? ProtocolError)?.code == .invalidRequest }
        await #expect {
            _ = try await rig.files.subscribe(SessionID(host: ManagerFixture.host, local: "ghost"))
        } throws: { ($0 as? ProtocolError)?.code == .notFound }
        #expect(rig.watching.started == 0)

        let home = try await rig.home()
        let events = try await rig.files.subscribe(home)
        await rig.files.shutdown()
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(rig.watching.stopped == 1)
        await #expect(throws: ProtocolError.self) { _ = try await rig.files.subscribe(home) }
    }
}
