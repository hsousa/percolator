import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

private func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}

/// Opens once; every waiter (before or after) goes on.
private actor DiffLatch {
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
    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

private struct Rig {
    let f: ManagerFixture
    let watching: FakeWatching
    let service: DiffService
    let summaries: DiffSummaries

    static func make() async throws -> Rig {
        let f = try await ManagerFixture.make()
        let watching = FakeWatching()
        let summaries = DiffSummaries()
        let service = DiffService(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            watches: SessionWatches(watching: watching), debounce: .milliseconds(20), summaries: summaries
        )
        return Rig(f: f, watching: watching, service: service, summaries: summaries)
    }
}

@Suite(.timeLimit(.minutes(1))) struct DiffServiceTests {
    /// #728: a watch shares its newest summary with `GitStatusService` from the subscribe on, and takes it back when the
    /// last subscriber goes or the session is forgotten.
    @Test func aWatchSharesItsNewestSummaryUntilItEnds() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        var changes = rig.summaries.changes().makeAsyncIterator()
        do {
            let (summary, events) = try await rig.service.subscribe(session.id)
            #expect(rig.summaries.summary(session.id) == summary)
            #expect(await changes.next() == session.id)

            try GitFixture.write("new\n", to: "New.txt", in: rig.f.repo)
            rig.watching.fire()
            var iterator = events.makeAsyncIterator()
            let next = try #require(await iterator.next())
            #expect(rig.summaries.summary(session.id) == next)
            #expect(await changes.next() == session.id)
        } // the only subscriber goes
        #expect(await waitFor { await rig.service.watchCount() == 0 })
        #expect(rig.summaries.summary(session.id) == nil)
        #expect(await changes.next() == session.id)

        let (summary, kept) = try await rig.service.subscribe(session.id)
        #expect(rig.summaries.summary(session.id) == summary)
        await rig.service.forget([session.id])
        #expect(rig.summaries.summary(session.id) == nil)
        withExtendedLifetime(kept) {}
    }

    /// An archived session's workspace may be gone (a removed worktree): its next change ends the watch and its streams
    /// instead of running git there on every change.
    @Test(.timeLimit(.minutes(1)))
    func aChangeAfterTheArchiveEndsTheWatch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, events) = try await rig.service.subscribe(session.id)
        #expect(await rig.service.watchCount() == 1)

        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        rig.watching.fire()
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await rig.service.watchCount() == 0)
        #expect(rig.watching.stopped == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func forgettingASessionEndsItsStreamsAndStopsItsWatcher() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, events) = try await rig.service.subscribe(session.id)
        #expect(await rig.service.watchCount() == 1)
        await rig.service.forget([session.id])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await rig.service.watchCount() == 0)
        #expect(rig.watching.stopped == 1)
        // Unknown or already forgotten ids are ignored.
        await rig.service.forget([session.id, SessionID(host: ManagerFixture.host, local: "nope")])
        #expect(rig.watching.stopped == 1)
    }

    /// A subscribe that resolved the session before it was forgotten makes no watch afterwards (nothing would end it).
    @Test(.timeLimit(.minutes(1)))
    func aSubscribeInFlightWhenTheSessionIsForgottenMakesNoWatch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let arrived = DiffLatch(), release = DiffLatch()
        await rig.service.setBeforeWatchForTesting {
            await arrived.open()
            await release.wait()
        }
        let service = rig.service
        let subscribing = Task { try await service.subscribe(session.id) }
        // A time limit cancels only this test's task: it cancels the subscribe too (killing its git), so neither waits on.
        await withTaskCancellationHandler {
            await arrived.wait()
            await rig.service.forget([session.id])
            await release.open()
            await #expect(throws: ProtocolError.self) { try await subscribing.value }
        } onCancel: {
            subscribing.cancel()
        }
        #expect(await rig.service.watchCount() == 0)
        #expect(rig.watching.started == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeReturnsTheCurrentSummary() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try GitFixture.write("new\n", to: "New.txt", in: rig.f.repo)

        let (summary, _) = try await rig.service.subscribe(session.id)
        #expect(summary.sessionID == session.id)
        #expect(summary.revision == 1)
        #expect(summary.base == "HEAD")
        #expect(summary.files.map(\.path) == ["New.txt"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeSessionAlsoWatchesItsGitDirectoryAndTheSharedOne() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let project = try await rig.f.manager.addProject(path: rig.f.repo.path)
        let root = try await rig.f.rootSession()
        let worktree = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        _ = try await rig.service.subscribe(root.id)
        _ = try await rig.service.subscribe(worktree.id)

        let watched = rig.watching.gitDirs
        try #require(watched.count == 2)
        #expect(watched[0].isEmpty) // a root session's .git is inside its root
        #expect(rig.watching.sharedGitDirs[0].isEmpty)
        let common = rig.f.repo.appending(path: ".git").canonicalized.path
        // The worktree's own directory gets HEAD, index and refs; the common one (the main checkout's) only its refs.
        #expect(watched[1].count == 1)
        #expect(watched[1].allSatisfy { $0.path.hasPrefix(common + "/worktrees/") })
        #expect(rig.watching.sharedGitDirs[1].map(\.path) == [common])
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeIsPushedOnceWithAHigherRevisionAndUnchangedContentIsNot() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, events) = try await rig.service.subscribe(session.id)
        var iterator = events.makeAsyncIterator()

        rig.watching.fire() // nothing changed: no push
        try await Task.sleep(for: .milliseconds(150))
        try GitFixture.write("changed\n", to: "README.md", in: rig.f.repo)
        rig.watching.fire()

        let update = try #require(await iterator.next())
        #expect(update.revision == 2)
        #expect(update.files.map(\.path) == ["README.md"])
    }

    /// Writes under an ignored folder (build output) recompute nothing; a real edit afterwards is still pushed (#645).
    @Test(.timeLimit(.minutes(1)))
    func ignoredBuildOutputIsDroppedAndARealEditStillPushes() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try GitFixture.write("out/\n", to: ".gitignore", in: rig.f.repo)
        let (_, events) = try await rig.service.subscribe(session.id)
        var iterator = events.makeAsyncIterator()

        try GitFixture.write("object\n", to: "out/a.o", in: rig.f.repo)
        rig.watching.fire(path: rig.f.repo.path + "/out/a.o")
        #expect(await eventually { await rig.service.droppedCount() == 1 })
        try GitFixture.write("changed\n", to: "README.md", in: rig.f.repo)
        rig.watching.fire(path: rig.f.repo.path + "/README.md")

        let update = try #require(await iterator.next())
        #expect(update.revision == 2)
        #expect(update.files.map(\.path).sorted() == [".gitignore", "README.md"])
    }

    /// FSEvents refused the workspace (#253): the session is polled, so a change still reaches the subscriber.
    @Test(.timeLimit(.minutes(1)))
    func aRefusedWatchIsPolledAndAChangeIsStillPushed() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = DiffService(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            watches: SessionWatches(watching: RefusingWatching(), pollInterval: .milliseconds(30)), debounce: .milliseconds(20)
        )
        let session = try await f.rootSession()
        let (_, events) = try await service.subscribe(session.id)
        try GitFixture.write("changed\n", to: "README.md", in: f.repo)

        let update = try #require(await firstElements(1, of: events)?.first)
        #expect(update.revision == 2)
        #expect(update.files.map(\.path) == ["README.md"])
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribersShareOneWatcherAndTheLastOneToLeaveStopsIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, first) = try await rig.service.subscribe(session.id)
        let (_, second) = try await rig.service.subscribe(session.id)
        #expect(rig.watching.started == 1)
        #expect(await rig.service.watchCount() == 1)

        let firstTask = Task { for await _ in first {} }
        firstTask.cancel()
        await firstTask.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.watching.stopped == 0)

        let secondTask = Task { for await _ in second {} }
        secondTask.cancel()
        await secondTask.value
        #expect(await eventually { rig.watching.stopped == 1 })
        #expect(await rig.service.watchCount() == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func filesComeBackAsHunksAndUnknownOrUnsafePathsAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try GitFixture.write("hello\nthere\n", to: "README.md", in: rig.f.repo)

        let file = try await rig.service.file(session.id, path: "README.md")
        #expect(file.path == "README.md")
        #expect(file.hunks.count == 1)
        #expect(!file.hash.isEmpty)

        for bad in ["", "/etc/passwd", "../outside", "a/../../b"] {
            do {
                _ = try await rig.service.file(session.id, path: bad)
                Issue.record("expected \(bad) to be refused")
            } catch let error as ProtocolError {
                #expect(error.code == .invalidRequest)
            }
        }
        do {
            _ = try await rig.service.file(session.id, path: "Untouched.txt")
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPlainFolderHasNoDiffAndAnUnknownSessionIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let folder = rig.f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await rig.f.manager.addProject(path: folder.path)
        let session = try await rig.f.manager.createSession(SessionCreateParams(projectID: project.id, name: "n", workspace: .root)).session

        do {
            _ = try await rig.service.subscribe(session.id)
            Issue.record("expected notAGitRepo")
        } catch let error as ProtocolError {
            #expect(error.code == .notAGitRepo)
        }
        do {
            _ = try await rig.service.subscribe(SessionID(host: ManagerFixture.host, local: "nope"))
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownEndsEveryStreamAndStopsEveryWatcher() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, events) = try await rig.service.subscribe(session.id)
        await rig.service.shutdown()
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(rig.watching.stopped == 1)
    }
}
