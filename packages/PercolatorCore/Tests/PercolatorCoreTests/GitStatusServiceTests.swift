import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    await waitFor(condition)
}

/// Runs real git, recording each call (with its folder and start/end times) and how many ran at once. `failing` makes
/// every call throw (a transient failure: not "not a git repository").
private final class RecordingRunner: CommandRunning {
    struct Record {
        var arguments: [String]
        var directory: String?
        var start: ContinuousClock.Instant
        var end: ContinuousClock.Instant?
    }

    struct Flake: Error {}

    private struct State {
        var calls: [[String]] = []
        var records: [Record] = []
        var inFlight = 0
        var maxInFlight = 0
        var failing = false
        var duringRun: (@Sendable (_ arguments: [String], _ directory: String?) -> Void)?
        var heldFolder: String?
    }

    private let state = Mutex(State())
    private let base = ProcessRunner()
    private let delay: Duration

    init(delay: Duration = .zero) {
        self.delay = delay
    }

    var calls: [[String]] { state.withLock { $0.calls } }
    var records: [Record] { state.withLock { $0.records } }
    var statusCalls: Int { calls.filter { $0.contains("status") }.count }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }
    var inFlight: Int { state.withLock { $0.inFlight } }
    var failing: Bool {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }

    /// Calls in this folder wait until it is nil again.
    var heldFolder: String? {
        get { state.withLock { $0.heldFolder } }
        set { state.withLock { $0.heldFolder = newValue } }
    }

    /// Called with each call's arguments and folder while it runs (before git starts).
    func setDuringRun(_ hook: (@Sendable (_ arguments: [String], _ directory: String?) -> Void)?) {
        state.withLock { $0.duringRun = hook }
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        let directory = currentDirectory?.standardizedFileURL.path
        let (index, fail, hook) = state.withLock { state in
            state.calls.append(arguments)
            state.records.append(Record(arguments: arguments, directory: directory, start: .now))
            state.inFlight += 1
            state.maxInFlight = max(state.maxInFlight, state.inFlight)
            return (state.records.count - 1, state.failing, state.duringRun)
        }
        defer {
            state.withLock { state in
                state.inFlight -= 1
                state.records[index].end = .now
            }
        }
        hook?(arguments, directory)
        if delay > .zero { try await Task.sleep(for: delay) }
        while let directory, heldFolder == directory { try await Task.sleep(for: .milliseconds(5)) }
        if fail { throw Flake() }
        return try await base.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }
}

/// A watcher that never starts (FSEvents refused the folder).
private struct FailingWatching: FileWatching {
    struct Handle: FileWatchHandle {
        var isWatching: Bool { false }
        func stop() {}
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        Handle()
    }
}

/// Reports a change while the watch is being created, before the service's first refresh runs.
private struct EagerWatching: FileWatching {
    struct Handle: FileWatchHandle {
        func stop() {}
    }

    func watch(_ root: URL, gitDirs: [URL], sharedGitDirs: [URL], onChange: @escaping @Sendable (FileEvents) -> Void) -> any FileWatchHandle {
        onChange(FileEvents(paths: [root.path]))
        return Handle()
    }
}

/// Records `.sessionUpserted` events from the hub.
private final class UpsertLog: Sendable {
    private final class Box: Sendable {
        let sessions = Mutex<[Session]>([])
    }

    private let box: Box
    private let task: Task<Void, Never>

    init(hub: EventHub, session id: SessionID) {
        let events = hub.subscribe()
        let box = Box()
        self.box = box
        task = Task {
            for await event in events {
                if case let .sessionUpserted(session) = event.event, session.id == id { box.sessions.withLock { $0.append(session) } }
            }
        }
    }

    var sessions: [Session] { box.sessions.withLock { $0 } }
    func cancel() { task.cancel() }
}

private struct Rig {
    let f: ManagerFixture
    let watching: FakeWatching
    let runner: RecordingRunner
    let service: GitStatusService

    static func make(
        watching custom: (any FileWatching)? = nil, pollInterval: Duration = .seconds(30), delay: Duration = .zero,
        maxConcurrent: Int = 2, maxBackoff: Duration = .seconds(4), clock: any Clock<Duration> = ContinuousClock(),
        unviewedInterval: Duration? = nil, visibility: SessionVisibility? = nil, diffs: DiffSummaries? = nil
    ) async throws -> Rig {
        let f = try await ManagerFixture.make()
        let watching = FakeWatching()
        let runner = RecordingRunner(delay: delay)
        let service = GitStatusService(
            store: f.store, hub: f.hub, git: Git(runner: runner), watching: custom ?? watching, debounce: .milliseconds(50),
            maxBackoff: maxBackoff, pollInterval: pollInterval, maxConcurrent: maxConcurrent, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()), clock: clock,
            unviewedInterval: unviewedInterval, visibility: visibility, diffs: diffs
        )
        return Rig(f: f, watching: watching, runner: runner, service: service)
    }

    func git(_ id: SessionID) async -> GitSummary? {
        await f.store.session(id)?.git
    }

    func worktree(baseRef: String? = "main") async throws -> (Session, URL) {
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: baseRef))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return (session, URL(fileURLWithPath: path, isDirectory: true))
    }
}

@Suite(.timeLimit(.minutes(1))) struct GitStatusParseTests {
    @Test func aCleanRepository() {
        let status = "# branch.oid 1234567890abcdef\n# branch.head main\n"
        #expect(GitStatusService.parse(status: status, additions: 0, deletions: 0, baseAheadBehind: nil)
            == GitSummary(branch: "main", detached: false, additions: 0, deletions: 0, ahead: 0, behind: 0, dirtyFiles: 0))
    }

    @Test func aheadAndBehindComeFromTheUpstreamLine() {
        let status = "# branch.oid abc\n# branch.head feature\n# branch.upstream origin/feature\n# branch.ab +3 -2\n1 .M N... 100644 100644 100644 a b README.md\n"
        let summary = GitStatusService.parse(status: status, additions: 5, deletions: 1, baseAheadBehind: nil)
        #expect(summary == GitSummary(branch: "feature", additions: 5, deletions: 1, ahead: 3, behind: 2, dirtyFiles: 1))
    }

    @Test func theBaseCountsWinOverTheUpstream() {
        let status = "# branch.oid abc\n# branch.head feature\n# branch.ab +3 -2\n"
        let summary = GitStatusService.parse(status: status, additions: 0, deletions: 0, baseAheadBehind: (ahead: 1, behind: 4))
        #expect(summary.ahead == 1)
        #expect(summary.behind == 4)
    }

    @Test func aDetachedHeadShowsItsShortHash() {
        let status = "# branch.oid 0123456789abcdef0123\n# branch.head (detached)\n"
        let summary = GitStatusService.parse(status: status, additions: 0, deletions: 0, baseAheadBehind: nil)
        #expect(summary.detached)
        #expect(summary.branch == "0123456")
    }

    @Test func untrackedFilesAloneMakeItDirty() {
        let status = "# branch.oid abc\n# branch.head main\n? new.txt\n? other.txt\n"
        #expect(GitStatusService.parse(status: status, additions: 2, deletions: 0, baseAheadBehind: nil).dirtyFiles == 2)
    }
}

@Suite(.timeLimit(.minutes(1))) struct GitStatusServiceTests {
    @Test(.timeLimit(.minutes(1)))
    func aCleanRepoSessionGetsBranchMainAndCleanSummary() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })
        #expect(await rig.git(session.id) == GitSummary(branch: "main"))
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func editingAFilePublishesNewAdditionsAfterTheDebounce() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })

        try GitFixture.write("hello\nmore\nlines\n", to: "README.md", in: rig.f.repo)
        rig.watching.fire()
        #expect(await eventually { (await rig.git(session.id)?.additions ?? 0) > 0 })
        let git = await rig.git(session.id)
        #expect(git?.additions == 2)
        #expect(git?.dirtyFiles == 1)
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func burstOfEventsRunsGitOncePerDebounce() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.rootSession()
        await rig.service.start()
        let live = await rig.f.store.listedSessions().map(\.id)
        #expect(await eventually {
            var all = true
            for id in live where await rig.git(id) == nil { all = false }
            return all
        })
        try await Task.sleep(for: .milliseconds(200))
        let before = rig.runner.statusCalls

        for _ in 0..<10 { rig.watching.fire() }
        try await Task.sleep(for: .milliseconds(600))
        // One run per watched session, not one per event.
        #expect(rig.runner.statusCalls - before == live.count)
        await rig.service.stop()
    }

    /// Continuous churn that changes nothing must not run git back to back: a change during a run re-arms the wait, a
    /// debounce (50 ms) after the first change, then doubled per run in a row that published nothing (#645). On a manual
    /// clock (#472): a wall-clock churn window fit too few git runs under load to show any gap.
    @Test(.timeLimit(.minutes(1)))
    func unchangedChurnBacksOffUpToTheCap() async throws {
        try await churn(waits: [50, 100, 150, 150], maxBackoff: .milliseconds(150), changing: false)
    }

    /// Churn whose runs keep publishing (a real edit each time) keeps the plain debounce: no backoff.
    @Test(.timeLimit(.minutes(1)))
    func changingChurnKeepsTheDebounce() async throws {
        try await churn(waits: [50, 50, 50], maxBackoff: .seconds(4), changing: true)
    }

    @Test func backoffDoublesPerUnchangedRunUpToItsCap() {
        let base = Duration.milliseconds(500)
        #expect(GitStatusService.backoff(debounce: base, unchanged: 0, max: .seconds(4)) == base)
        #expect(GitStatusService.backoff(debounce: base, unchanged: 1, max: .seconds(4)) == .seconds(1))
        #expect(GitStatusService.backoff(debounce: base, unchanged: 3, max: .seconds(4)) == .seconds(4))
        #expect(GitStatusService.backoff(debounce: base, unchanged: 1_000, max: .seconds(4)) == .seconds(4))
    }

    /// #1282: commits landed on the base's upstream while the local base stayed behind count neither ahead nor in +/−;
    /// behind counts what the upstream has that the branch lacks.
    @Test(.timeLimit(.minutes(1)))
    func commitsOnTheBasesUpstreamAreNotAhead() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.addOrigin(to: rig.f.repo)
        let (session, path) = try await rig.worktree()
        try await GitFixture.commitFile("Mine.txt", in: path)
        try await GitFixture.git(["switch", "-c", "elsewhere"], in: rig.f.repo)
        try await GitFixture.commitFile("Other.txt", in: rig.f.repo)
        try await GitFixture.commitFile("Later.txt", in: rig.f.repo)
        try await GitFixture.git(["push", "origin", "elsewhere~1:main"], in: rig.f.repo)
        try await GitFixture.git(["switch", "main"], in: rig.f.repo)
        try await GitFixture.git(["rebase", "origin/main"], in: path)
        try await GitFixture.git(["push", "origin", "elsewhere:main"], in: rig.f.repo)
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })
        let git = await rig.git(session.id)
        #expect(git?.ahead == 1)
        #expect(git?.behind == 1)
        #expect(git?.additions == 1)
        await rig.service.stop()
    }

    /// A top-level folder named like the base (`main/`) never makes the base read as a path.
    @Test(.timeLimit(.minutes(1)))
    func aFolderNamedLikeTheBaseStillCountsAhead() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.commitFile("main/inside.txt", in: rig.f.repo)
        let (session, path) = try await rig.worktree()
        try await GitFixture.commitFile("Mine.txt", in: path)
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id)?.ahead == 1 })
        await rig.service.stop()
    }

    /// Build output under an ignored folder runs no git status at all; a source edit afterwards still publishes one
    /// debounce after its change (#645).
    @Test(.timeLimit(.minutes(1)))
    func ignoredBuildOutputRunsNoStatusAndAnEditStillPublishesPromptly() async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock)
        defer { rig.f.temp.remove() }
        let (session, path) = try await rig.worktree(baseRef: "main")
        try GitFixture.write("build-out/\n", to: ".gitignore", in: path)
        await rig.service.start()
        let live = await rig.f.store.listedSessions().map(\.id)
        #expect(await waitFor {
            for id in live where await rig.git(id) == nil { return false }
            return true
        })
        let before = try #require(await rig.git(session.id))
        let directory = path.standardizedFileURL.path
        let root = path.canonicalized.path
        let statusRuns: @Sendable () -> Int = {
            rig.runner.records.filter { $0.directory == directory && $0.arguments.contains("status") }.count
        }
        let runs = statusRuns()

        rig.watching.fire([root + "/build-out/debug/a.o", root + "/build-out/debug/b.o"], in: path)
        #expect(await waitFor { await rig.service.droppedCount() == 1 })
        let calls = rig.runner.calls.count
        // Known now: dropped without git.
        rig.watching.fire([root + "/build-out/release/c.o"], in: path)
        #expect(await waitFor { await rig.service.droppedCount() == 2 })
        #expect(rig.runner.calls.count == calls)
        #expect(clock.sleeperCount == 0)
        #expect(statusRuns() == runs)

        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire([root + "/README.md"], in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(49))
        #expect(clock.sleeperCount == 1)
        #expect(statusRuns() == runs)
        clock.advance(by: .milliseconds(1))
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > before.additions })
        await rig.service.stop()
    }

    /// Fires a change in a worktree, then one during every status run there; expects each run `waits[i]` ms after the
    /// previous one (`changing`: each run first edits README.md, so it publishes).
    private func churn(waits: [Int], maxBackoff: Duration, changing: Bool) async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(maxBackoff: maxBackoff, clock: clock)
        defer { rig.f.temp.remove() }
        let (_, path) = try await rig.worktree(baseRef: "main")
        await rig.service.start()
        // Both sessions (the project's home and the worktree) through their first run, before any change.
        let live = await rig.f.store.listedSessions().map(\.id)
        #expect(await waitFor {
            for id in live where await rig.git(id) == nil { return false }
            return true
        })

        let directory = path.standardizedFileURL.path
        let statusRuns: @Sendable () -> Int = {
            rig.runner.records.filter { $0.directory == directory && $0.arguments.contains("status") && $0.end != nil }.count
        }
        // Continuous churn in the worktree alone: every status run there sees a change while it runs.
        let edits = Mutex(0)
        rig.runner.setDuringRun { arguments, folder in
            guard folder == directory, arguments.contains("status") else { return }
            if changing {
                let lines = edits.withLock { count -> Int in
                    count += 1
                    return count
                }
                try? GitFixture.write("hello\n" + String(repeating: "more\n", count: lines), to: "README.md", in: path)
            }
            rig.watching.fire(in: path)
        }
        var runs = statusRuns()
        rig.watching.fire(in: path)
        for (round, wait) in waits.enumerated() {
            await clock.waitForSleepers(1)
            #expect(clock.sleeperCount == 1, "round \(round)")
            #expect(statusRuns() == runs, "round \(round): no run before the wait")
            clock.advance(by: .milliseconds(wait - 1))
            #expect(clock.sleeperCount == 1, "round \(round): still waiting 1 ms early")
            #expect(statusRuns() == runs, "round \(round): not 1 ms early")
            clock.advance(by: .milliseconds(1))
            let next = runs + 1
            #expect(await waitFor { statusRuns() == next }, "round \(round)")
            runs = next
        }
        rig.runner.setDuringRun(nil)
        await rig.service.stop()
    }

    /// A quiet repo still publishes one debounce after a single change, not later.
    @Test(.timeLimit(.minutes(1)))
    func aSingleChangePublishesPromptly() async throws {
        // The debounce on a manual clock: "one debounce, not later" without a wall-clock window (#461).
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock)
        defer { rig.f.temp.remove() }
        // A worktree (its own folder, so the change reaches its watch alone) once every session's first run is over: a
        // change to the repo also reached the project home's watch, whose sleep could be the one waited for while this
        // session's debounce started only after the advance (#472).
        let (session, path) = try await rig.worktree(baseRef: "main")
        await rig.service.start()
        let live = await rig.f.store.listedSessions().map(\.id)
        #expect(await waitFor {
            for id in live where await rig.git(id) == nil { return false }
            return true
        })
        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(49))
        #expect((await rig.git(session.id)?.additions ?? 0) == 0, "not before the debounce (\(clock.sleeperCount) sleeping)")
        clock.advance(by: .milliseconds(1))
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > 0 })
        await rig.service.stop()
    }

    /// A failing or timed-out git run keeps the last summary: only a missing workspace or a non-repo clears it.
    @Test(.timeLimit(.minutes(1)))
    func aTransientFailureKeepsTheLastSummary() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.refresh(session.id)
        let before = try #require(await rig.git(session.id))
        rig.runner.failing = true
        await rig.service.refresh(session.id)
        #expect(await rig.git(session.id) == before)
        rig.runner.failing = false
        await rig.service.refresh(session.id)
        #expect(await rig.git(session.id) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func notAGitRepoLeavesGitNil() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await rig.f.manager.addProject(path: plain.path)
        let home = try await rig.f.rootSession(in: project.id).id
        await rig.service.start()
        await rig.service.refresh(home)
        #expect(await rig.git(home) == nil)
        #expect(rig.runner.statusCalls >= 1)
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func removedWorktreePathLeavesNilWithoutCrash() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, path) = try await rig.worktree()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })

        try FileManager.default.removeItem(at: path)
        await rig.service.refresh(session.id)
        #expect(await rig.git(session.id) == nil)
        await rig.service.refresh(session.id) // still fine
        #expect(await rig.git(session.id) == nil)
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [SessionStatus.archived, .missing])
    func aSessionLeavingLiveStopsItsWatcherAndClearsGit(status: SessionStatus) async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })
        let stoppedBefore = rig.watching.stopped

        if status == .archived {
            _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        } else {
            try await rig.f.store.updateSession(session.id) { $0.status = .missing }
        }
        #expect(await eventually { rig.watching.stopped == stoppedBefore + 1 })
        #expect(await eventually { await rig.git(session.id) == nil })
        // No watcher for it anymore: a change doesn't bring git back.
        try GitFixture.write("x\n", to: "New.txt", in: rig.f.repo)
        rig.watching.fire()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await rig.git(session.id) == nil)
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func forgettingARemovedProjectsSessionsStopsTheirWatchesAndAReplayedUpsertStartsNone() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let home = try await rig.f.rootSession(in: session.projectID, named: "second").id
        await rig.service.start()
        // Both root sessions are live; a summary means its watch has its handle.
        #expect(await eventually {
            let rootGit = await rig.git(session.id), homeGit = await rig.git(home)
            return rootGit != nil && homeGit != nil
        })
        #expect(await rig.service.watchCount() == 2)
        let stoppedBefore = rig.watching.stopped

        _ = try await rig.f.manager.removeProject(session.projectID, removeWorktrees: false, force: false)
        await rig.service.forget([session.id, home])
        #expect(rig.watching.stopped == stoppedBefore + 2)
        #expect(await rig.service.watchCount() == 0)
        // An upsert of a gone session arriving late finds no project: no new watch. A project added after it is a barrier
        // (events are handled in order): once its session is watched, the late upsert has been handled.
        rig.f.hub.publish(.sessionUpserted(session))
        let other = try await GitFixture.makeRepository(in: rig.f.temp.url, name: "other")
        let added = try await rig.f.manager.addProject(path: other.path)
        let addedHome = try await rig.f.rootSession(in: added.id).id
        #expect(await eventually { await rig.git(addedHome) != nil })
        #expect(await rig.service.watchCount() == 1)
        await rig.service.stop()
    }

    /// The first refresh covers a change reported while the watch was created: no second run when the debounce expires.
    @Test(.timeLimit(.minutes(1)))
    func aChangeRightBeforeTheFirstRefreshRunsGitOnce() async throws {
        let rig = try await Rig.make(watching: EagerWatching())
        defer { rig.f.temp.remove() }
        _ = try await rig.f.rootSession()
        let live = await rig.f.store.listedSessions().count
        await rig.service.start()
        #expect(await eventually { rig.runner.statusCalls >= live })
        try await Task.sleep(for: .milliseconds(500)) // well past the 50 ms debounce
        #expect(rig.runner.statusCalls == live)
        await rig.service.stop()
    }

    /// Stopping cancels refreshes waiting on the gate and those running: no git process is left, the gate still works.
    @Test(.timeLimit(.minutes(1)))
    func stoppingWhileRefreshesWaitOnTheGateLeavesNothingRunning() async throws {
        let rig = try await Rig.make(delay: .milliseconds(100), maxConcurrent: 1)
        defer { rig.f.temp.remove() }
        for index in 0..<4 { _ = try await rig.f.rootSession(named: "s\(index)") }
        await rig.service.start()
        // Scans and first refreshes of the sessions contend for the one slot.
        #expect(await eventually { rig.runner.calls.count >= 4 && rig.runner.inFlight == 1 })
        await rig.service.stop()
        #expect(await eventually { rig.runner.inFlight == 0 })
        // Counted once stopped: a waiter the gate had already handed the slot to may still start its one call.
        // Settled first: `inFlight == 0` can be seen in the instant before the handed-over waiter starts its call (#337).
        var calls = rig.runner.calls.count
        while !(await staysFalse(for: .milliseconds(150), { rig.runner.calls.count != calls })) {
            calls = rig.runner.calls.count
        }
        try await Task.sleep(for: .milliseconds(700))
        #expect(rig.runner.calls.count == calls) // the cancelled waiters never ran
        #expect(rig.runner.inFlight == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledGateWaiterGivesUpItsPlace() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let waiters = (0..<5).map { _ in Task { try await gate.acquire() } }
        try await Task.sleep(for: .milliseconds(100))
        for waiter in waiters { waiter.cancel() }
        for waiter in waiters {
            await #expect(throws: CancellationError.self) { try await waiter.value }
        }
        await gate.release()
        try await gate.acquire() // the slot was not leaked to a cancelled waiter
        await gate.release()
        let cancelledFirst = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await gate.acquire()
        }
        await #expect(throws: CancellationError.self) { try await cancelledFirst.value }
        try await gate.acquire()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionCreatedAfterStartIsWatched() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.service.start()
        let session = try await rig.f.rootSession()
        #expect(await eventually { await rig.git(session.id) != nil })
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func watcherFailureFallsBackToPolling() async throws {
        let rig = try await Rig.make(watching: FailingWatching(), pollInterval: .milliseconds(30))
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })

        try GitFixture.write("polled\n", to: "New.txt", in: rig.f.repo) // no watcher event at all
        #expect(await eventually { await rig.git(session.id)?.additions == 1 })
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func neverMoreThanTwoGitProcessesAtOnce() async throws {
        let rig = try await Rig.make(delay: .milliseconds(20))
        defer { rig.f.temp.remove() }
        for index in 0..<5 { _ = try await rig.f.rootSession(named: "s\(index)") }
        let ids = await rig.f.store.listedSessions().map(\.id)
        #expect(ids.count == 5)
        await rig.service.start()
        #expect(await eventually {
            var all = true
            for id in ids where await rig.git(id) == nil { all = false }
            return all
        })
        #expect(rig.runner.maxInFlight == 2)
        await rig.service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unchangedSummaryDoesNotPublishAgain() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        await rig.service.start()
        #expect(await eventually { await rig.git(session.id) != nil })
        // The first scan's run for every session (the home too) has landed.
        let ids = await rig.f.store.listedSessions().map(\.id)
        #expect(await eventually { rig.runner.statusCalls >= ids.count })
        try await Task.sleep(for: .milliseconds(300))

        let settled = try #require(await rig.f.store.session(session.id))
        let log = UpsertLog(hub: rig.f.hub, session: session.id)
        let before = rig.runner.statusCalls
        rig.watching.fire()
        await rig.service.refresh(session.id)
        #expect(await eventually { rig.runner.statusCalls >= before + 1 + ids.count })
        try await Task.sleep(for: .milliseconds(300))
        // Other upserts of the session (agent state) may land; none repeats the settled session or carries another summary.
        #expect(log.sessions.allSatisfy { $0.git == settled.git })
        #expect(!log.sessions.contains(settled))
        log.cancel()
        await rig.service.stop()
    }

    /// The row's +/− is the whole change against the base: a commit moves lines from uncommitted to committed, never
    /// back to zero.
    @Test(.timeLimit(.minutes(1)))
    func committingDoesNotResetAdditions() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, path) = try await rig.worktree(baseRef: "main")

        try GitFixture.write("one\ntwo\n", to: "Feature.txt", in: path)
        await rig.service.refresh(session.id)
        #expect(await rig.git(session.id)?.additions == 2)

        try await GitFixture.commitAll("feature", in: path)
        await rig.service.refresh(session.id)
        var git = try #require(await rig.git(session.id))
        #expect(git.additions == 2)
        #expect(git.ahead == 1)
        #expect(git.behind == 0)
        #expect(git.dirtyFiles == 0)

        try GitFixture.write("three\n", to: "More.txt", in: path)
        await rig.service.refresh(session.id)
        git = try #require(await rig.git(session.id))
        #expect(git.additions == 3)
        #expect(git.ahead == 1)
        #expect(git.dirtyFiles == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeIsBehindWhenItsBaseMoves() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree(baseRef: "main")
        try GitFixture.write("upstream\n", to: "Upstream.txt", in: rig.f.repo)
        try await GitFixture.commitAll("upstream", in: rig.f.repo)
        await rig.service.refresh(session.id)
        let git = try #require(await rig.git(session.id))
        #expect(git.behind == 1)
        #expect(git.ahead == 0)
        #expect(git.additions == 0)
    }

    /// A root session has no base: it counts HEAD to the working tree, so committing does clear it.
    @Test(.timeLimit(.minutes(1)))
    func rootSessionCountsWorkingCopyOnly() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try GitFixture.write("a\nb\n", to: "Committed.txt", in: rig.f.repo)
        try await GitFixture.commitAll("committed", in: rig.f.repo)
        await rig.service.refresh(session.id)
        #expect(await rig.git(session.id) == GitSummary(branch: "main"))

        try GitFixture.write("c\n", to: "Loose.txt", in: rig.f.repo)
        await rig.service.refresh(session.id)
        let git = try #require(await rig.git(session.id))
        #expect(git.additions == 1)
        #expect(git.dirtyFiles == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func totalEqualsDiffComputerSummary() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, path) = try await rig.worktree(baseRef: "main")
        try GitFixture.write("one\ntwo\nthree\n", to: "A.txt", in: path)
        try GitFixture.write("bye\n", to: "README.md", in: path)
        try await GitFixture.commitAll("work", in: path)
        try GitFixture.write("one\n", to: "A.txt", in: path)
        try GitFixture.write("x\ny\n", to: "dir/B.txt", in: path)
        await rig.service.refresh(session.id)

        let computer = DiffComputer()
        let base = await computer.base(workspace: path, isWorktree: true, baseRef: "main")
        let files = try await computer.summary(workspace: path, base: base).files
        let git = try #require(await rig.git(session.id))
        #expect(git.additions == files.reduce(0) { $0 + $1.additions })
        #expect(git.deletions == files.reduce(0) { $0 + $1.deletions })
        #expect(git.additions > 0)
        #expect(git.deletions > 0)
    }
}

/// #728: sessions a client shows refresh at the plain debounce; the rest at most once per slow interval. A session with
/// a Diff watch takes its +/− from that watch's summary instead of running its own diff.
@Suite(.timeLimit(.minutes(1))) struct GitStatusVisibilityTests {
    static let slow = Duration.seconds(30)

    /// Starts the service and waits for every live session's first summary; returns the worktree session and folder.
    private func settled(_ rig: Rig) async throws -> (Session, URL) {
        let (session, path) = try await rig.worktree(baseRef: "main")
        await rig.service.start()
        let live = await rig.f.store.listedSessions().map(\.id)
        #expect(await waitFor {
            for id in live where await rig.git(id) == nil { return false }
            return true
        })
        return (session, path)
    }

    private func runs(_ rig: Rig, in folder: URL, _ command: String) -> Int {
        let directory = folder.standardizedFileURL.path
        return rig.runner.records.filter { $0.directory == directory && $0.arguments.contains(command) }.count
    }

    @Test func anUnviewedChangeWaitsTheSlowInterval() async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: SessionVisibility())
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: Self.slow - .milliseconds(1))
        #expect(clock.sleeperCount == 1)
        #expect((await rig.git(session.id)?.additions ?? 0) == 0)
        clock.advance(by: .milliseconds(1))
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > 0 })
        await rig.service.stop()
    }

    /// The acceptance check: a viewed session's edit still shows one debounce after it, while an unviewed session's
    /// change waits behind it.
    @Test func aViewedEditStillShowsAfterTheDebounceWhileUnviewedOnesWait() async throws {
        let clock = ManualClock()
        let visibility = SessionVisibility()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        _ = try await rig.f.rootSession(named: "root")
        let (session, path) = try await settled(rig)
        visibility.set([session.id], for: UUID())
        #expect(await waitFor { await rig.service.isViewed(session.id) })
        let homeRuns = runs(rig, in: rig.f.repo, "status")

        rig.watching.fire(in: rig.f.repo) // the root session: nobody shows it
        await clock.waitForSleepers(1)
        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(2)
        clock.advance(by: .milliseconds(49))
        #expect((await rig.git(session.id)?.additions ?? 0) == 0)
        clock.advance(by: .milliseconds(1))
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > 0 })
        #expect(runs(rig, in: rig.f.repo, "status") == homeRuns)
        clock.advance(by: Self.slow)
        #expect(await waitFor { runs(rig, in: rig.f.repo, "status") == homeRuns + 1 })
        await rig.service.stop()
    }

    /// #1635: every project has a workspace, so one nobody uses costs no watch and no git.
    @Test func anUnusedWorkspaceIsFollowedOnlyOnceShown() async throws {
        let visibility = SessionVisibility()
        let rig = try await Rig.make(unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        _ = try await settled(rig)
        let project = try #require(await rig.f.store.projects.first)
        let workspace = try #require(project.workspaceSessionID)
        #expect(await rig.service.watchCount() == 1, "the worktree session's")
        #expect(runs(rig, in: rig.f.repo, "status") == 0)
        visibility.set([workspace], for: UUID())
        #expect(await waitFor { await rig.git(workspace)?.branch == "main" })
        #expect(await rig.service.watchCount() == 2)
        await rig.service.stop()
    }

    /// Starting the workspace's watch runs git: a session shown next must not wait for it.
    @Test func aWorkspaceStartingItsWatchHoldsUpNoOtherShownSession() async throws {
        let visibility = SessionVisibility()
        let rig = try await Rig.make(unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        let (session, _) = try await settled(rig)
        let workspace = try #require(await rig.f.store.projects.first?.workspaceSessionID)
        let window = UUID(), folder = rig.f.repo.standardizedFileURL.path
        rig.runner.heldFolder = folder
        visibility.set([workspace], for: window)
        #expect(await waitFor { rig.runner.records.contains { $0.directory == folder && $0.end == nil } })
        visibility.set([session.id], for: window)
        #expect(await waitFor { await rig.service.isViewed(session.id) })
        rig.runner.heldFolder = nil
        await rig.service.stop()
    }

    @Test(arguments: [true, false])
    func aWorkspaceIsFollowedFromItsFirstAgentOrTerminal(agent: Bool) async throws {
        let rig = try await Rig.make(unviewedInterval: Self.slow, visibility: SessionVisibility())
        defer { rig.f.temp.remove() }
        _ = try await settled(rig)
        let workspace = try #require(await rig.f.store.projects.first?.workspaceSessionID)
        if agent {
            _ = try await rig.f.manager.createAgent(AgentCreateParams(sessionID: workspace, prompt: "hi"))
        } else {
            _ = try await rig.f.manager.openTerminal(TerminalOpenParams(sessionID: workspace, preset: nil, cols: 80, rows: 24))
        }
        #expect(await waitFor { await rig.git(workspace)?.branch == "main" })
        await rig.service.stop()
        await rig.f.terminals.shutdown()
    }

    @Test func becomingViewedRunsAWaitingRefreshAtOnce() async throws {
        let clock = ManualClock()
        let visibility = SessionVisibility()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        visibility.set([session.id], for: UUID())
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > 0 })
        #expect(clock.sleeperCount == 0) // the slow wait was dropped, not left to run again
        await rig.service.stop()
    }

    @Test func aSessionNoLongerShownGoesBackToTheSlowInterval() async throws {
        let clock = ManualClock()
        let visibility = SessionVisibility()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        let mac = UUID()
        visibility.set([session.id], for: mac)
        #expect(await waitFor { await rig.service.isViewed(session.id) })
        visibility.drop(mac) // the connection closed
        #expect(await waitFor { await !rig.service.isViewed(session.id) })
        try GitFixture.write("hello\nmore\n", to: "README.md", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(50))
        #expect(clock.sleeperCount == 1)
        #expect((await rig.git(session.id)?.additions ?? 0) == 0)
        clock.advance(by: Self.slow)
        #expect(await waitFor { (await rig.git(session.id)?.additions ?? 0) > 0 })
        await rig.service.stop()
    }

    /// Unviewed churn keeps the slow interval between reruns: no backoff below it.
    @Test func unviewedChurnRerunsAtTheSlowInterval() async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: SessionVisibility())
        defer { rig.f.temp.remove() }
        let (_, path) = try await settled(rig)
        let directory = path.standardizedFileURL.path
        rig.runner.setDuringRun { arguments, folder in
            guard folder == directory, arguments.contains("status") else { return }
            rig.watching.fire(in: path)
        }
        var before = runs(rig, in: path, "status")
        rig.watching.fire(in: path)
        for round in 0..<2 {
            await clock.waitForSleepers(1)
            clock.advance(by: Self.slow - .milliseconds(1))
            #expect(runs(rig, in: path, "status") == before, "round \(round)")
            clock.advance(by: .milliseconds(1))
            let next = before + 1
            #expect(await waitFor { runs(rig, in: path, "status") == next }, "round \(round)")
            before = next
        }
        rig.runner.setDuringRun(nil)
        await rig.service.stop()
    }

    @Test func aDiffWatchedSessionTakesItsPlusMinusFromTheDiffAndRunsNoDiffOfItsOwn() async throws {
        let clock = ManualClock()
        let diffs = DiffSummaries()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: SessionVisibility(), diffs: diffs)
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        let diffRuns = runs(rig, in: path, "diff"), untrackedRuns = runs(rig, in: path, "ls-files")
        let calls = rig.runner.calls.count

        // A Diff tab opens: its summary publishes +/− without any git, and the session counts as viewed.
        diffs.publish(Self.summary(session.id, additions: 7, deletions: 3), baseRef: "main")
        #expect(await waitFor { await rig.git(session.id)?.additions == 7 })
        #expect(await rig.git(session.id)?.deletions == 3)
        #expect(rig.runner.calls.count == calls)
        #expect(await rig.service.isViewed(session.id))

        // A change runs status (dirty count) at the plain debounce, but no diff: +/− still come from the Diff's summary.
        try GitFixture.write("x\n", to: "New.txt", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(50))
        #expect(await waitFor { await rig.git(session.id)?.dirtyFiles == 1 })
        #expect(await rig.git(session.id)?.additions == 7)
        #expect(runs(rig, in: path, "diff") == diffRuns)
        #expect(runs(rig, in: path, "ls-files") == untrackedRuns)

        // The Diff tab closes: the next change computes the diff itself again (1 line in the new file).
        diffs.remove(session.id)
        #expect(await waitFor { await !rig.service.isViewed(session.id) })
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: Self.slow)
        #expect(await waitFor { await rig.git(session.id)?.additions == 1 })
        #expect(runs(rig, in: path, "diff") > diffRuns)
        await rig.service.stop()
    }

    /// A Diff watch on another base (its config changed after it subscribed) counts as viewed but shares no +/−: they'd
    /// mix two bases with ahead/behind (review of #728).
    @Test func aDiffWatchOnAnotherBaseSharesNoPlusMinus() async throws {
        let clock = ManualClock()
        let diffs = DiffSummaries()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: SessionVisibility(), diffs: diffs)
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        let diffRuns = runs(rig, in: path, "diff")
        diffs.publish(Self.summary(session.id, additions: 7, deletions: 3), baseRef: "develop")
        #expect(await waitFor { await rig.service.isViewed(session.id) })
        try GitFixture.write("x\n", to: "New.txt", in: path)
        rig.watching.fire(in: path)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(50))
        #expect(await waitFor { await rig.git(session.id)?.additions == 1 })
        #expect(runs(rig, in: path, "diff") > diffRuns)
        await rig.service.stop()
    }

    /// Backoff earned by unchanged runs while nobody showed the session doesn't carry over once it is shown: the next
    /// rerun waits from the plain debounce (review of #728).
    @Test func becomingViewedStartsTheBackoffAfresh() async throws {
        let clock = ManualClock()
        let visibility = SessionVisibility()
        let rig = try await Rig.make(clock: clock, unviewedInterval: Self.slow, visibility: visibility)
        defer { rig.f.temp.remove() }
        let (session, path) = try await settled(rig)
        let directory = path.standardizedFileURL.path
        rig.runner.setDuringRun { arguments, folder in
            guard folder == directory, arguments.contains("status") else { return }
            rig.watching.fire(in: path)
        }
        var before = runs(rig, in: path, "status")
        rig.watching.fire(in: path)
        for _ in 0..<3 { // three unchanged runs while unviewed
            await clock.waitForSleepers(1)
            clock.advance(by: Self.slow)
            let next = before + 1
            #expect(await waitFor { runs(rig, in: path, "status") == next })
            before = next
        }
        await clock.waitForSleepers(1)
        visibility.set([session.id], for: UUID()) // runs the waiting refresh at once: one more unchanged run
        #expect(await waitFor { runs(rig, in: path, "status") == before + 1 })
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(99))
        #expect(runs(rig, in: path, "status") == before + 1)
        clock.advance(by: .milliseconds(1)) // 50 ms doubled once, not 50 ms · 2⁴
        #expect(await waitFor { runs(rig, in: path, "status") == before + 2 })
        rig.runner.setDuringRun(nil)
        await rig.service.stop()
    }

    /// Every session counts as viewed without `unviewedInterval` (tests' default): nothing waits the slow interval.
    @Test func withoutASlowIntervalEverySessionIsViewed() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        #expect(await rig.service.isViewed(session.id))
    }

    static func summary(_ id: SessionID, additions: Int, deletions: Int) -> DiffSummary {
        DiffSummary(
            sessionID: id, revision: 1, base: "main",
            files: [DiffFileSummary(path: "A.swift", status: .modified, additions: additions, deletions: deletions, hash: "h")], truncated: false
        )
    }
}
