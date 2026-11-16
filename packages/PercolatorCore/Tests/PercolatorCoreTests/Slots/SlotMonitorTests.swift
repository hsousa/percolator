import Darwin
import Foundation
import PercolatorProtocol
import Slots
import Synchronization
import Testing
@testable import PercolatorCore

/// Snapshots a subscriber received.
actor SlotPushes {
    private(set) var items: [SlotSnapshot] = []
    func append(_ snapshot: SlotSnapshot) { items.append(snapshot) }
    var last: SlotSnapshot? { items.last }
}

/// Records `signal` calls and answers with `result`.
final class SignalRecorder: Sendable {
    private let state = Mutex<[(Int32, Int32)]>([])
    let result: Int32
    init(result: Int32 = 0) { self.result = result }
    var calls: [(pid: Int32, signal: Int32)] { state.withLock { $0.map { (pid: $0.0, signal: $0.1) } } }
    var function: @Sendable (Int32, Int32) -> Int32 {
        { pid, signal in
            self.state.withLock { $0.append((pid, signal)) }
            return self.result
        }
    }
}

/// A temp `xcslot` store and a state store with a project (root session `home`) and a worktree session `wt` outside it.
struct SlotRig {
    let temp: TempDir
    let store: SlotStore
    let state: StateStore
    let project: Project
    let home: Session
    let worktree: Session
    let projectPath: String
    let worktreePath: String

    static func make() async throws -> SlotRig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try paths.createDirectories()
        let state = StateStore(paths: paths, hub: EventHub())
        try await state.load()
        let host = HostID(rawValue: "t")
        let projectURL = temp.url.appending(path: "snout", directoryHint: .isDirectory)
        let worktreeURL = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktreeURL, withIntermediateDirectories: true)
        let project = try await state.addProject(at: projectURL.path) {
            Project(id: ProjectID(host: host, local: "p"), name: "snout", path: projectURL.path, isGitRepository: true)
        }
        let home = Session(
            id: SessionID(host: host, local: "home"), projectID: project.id, name: "home", workspace: .root, status: .idle,
            agents: [], createdAt: Date(), lastActivityAt: Date()
        )
        let worktree = Session(
            id: SessionID(host: host, local: "wt"), projectID: project.id, name: "wt",
            workspace: .worktree(path: worktreeURL.path, branch: "b", baseRef: "main", owned: true), status: .idle,
            agents: [], createdAt: Date(), lastActivityAt: Date()
        )
        try await state.insert(home)
        try await state.insert(worktree)
        let store = SlotStore(root: temp.url.appending(path: "xcslot/v1", directoryHint: .isDirectory))
        return SlotRig(
            temp: temp, store: store, state: state, project: project, home: home, worktree: worktree,
            projectPath: projectURL.path, worktreePath: worktreeURL.path
        )
    }

    func monitor(
        signal: SignalRecorder = SignalRecorder(), poll: Duration = .milliseconds(100), beforeArming: (@Sendable () -> Void)? = nil
    ) -> SlotMonitor {
        SlotMonitor(store: store, sessions: state, signal: signal.function, pollInterval: poll, beforeArming: beforeArming)
    }

    func enqueue(in path: String, label: String = "build") throws -> HeldTicket {
        try store.enqueue(pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "snout", worktree: path), label: label, command: ["xcodebuild"])
    }

    /// Starts collecting a stream's pushes; cancel the task to end the subscription.
    static func collect(_ events: AsyncStream<SlotSnapshot>) -> (SlotPushes, Task<Void, Never>) {
        let pushes = SlotPushes()
        let task = Task {
            for await snapshot in events { await pushes.append(snapshot) }
        }
        return (pushes, task)
    }
}

/// Fails unless `body` throws a `ProtocolError` with `code`.
func expectCode(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
    do {
        try await body()
        Issue.record("expected \(code)", sourceLocation: sourceLocation)
    } catch let error as ProtocolError {
        #expect(error.code == code, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
    }
}

final class SlotCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

/// Waits (async, bounded) until `process` has exited and been reaped; false on timeout. Tests never call
/// `waitUntilExit()`: it blocks a cooperative thread (the in-process daemon shares the pool) and ignores time limits.
func slotExited(_ process: Process, timeout: Duration = .seconds(20)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while process.isRunning, ContinuousClock.now < deadline {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return !process.isRunning
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotMonitorTests {
    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersWithTheQueueNowMappedToSessions() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.worktreePath + "/App")
        defer { held.release() }
        let monitor = rig.monitor()
        let (snapshot, _) = await monitor.subscribe()
        #expect(snapshot.jobs.map(\.id) == ["xcode:\(held.ticket.seq)"])
        #expect(snapshot.jobs.first?.sessionID == rig.worktree.id)
        #expect(snapshot.jobs.first?.state == .waiting && snapshot.jobs.first?.position == 1)
        #expect(snapshot.revision == 1)
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func enqueueAndReleaseArePushedFromTheDirectoryWatchAlone() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        // The pool exists before subscribing, so its directories are watched; the poll is too slow to matter.
        try rig.enqueue(in: rig.projectPath).release()
        let monitor = rig.monitor(poll: .seconds(60))
        let (initial, events) = await monitor.subscribe()
        #expect(initial.jobs.isEmpty)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        let held = try rig.enqueue(in: rig.projectPath)
        #expect(await waitFor { await pushes.last?.jobs.first?.sessionID == rig.home.id })
        held.release()
        #expect(await waitFor { await pushes.last?.jobs.isEmpty == true })
        let revisions = await pushes.items.map(\.revision)
        #expect(revisions == revisions.sorted() && Set(revisions).count == revisions.count)
        await monitor.shutdown()
    }

    /// #615: the watch opens its sources on its own queue, which a loaded machine runs later than `subscribe` reads the
    /// store. The change right after subscribing still comes from the watch (the poll never fires here).
    @Test(.timeLimit(.minutes(1)))
    func aChangeRightAfterSubscribingIsPushedHoweverSlowlyTheWatchStarts() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try rig.enqueue(in: rig.projectPath).release()
        // A fixed stall of the watch queue, not a wait: it stands for the load.
        let monitor = rig.monitor(poll: TestTiming.beyondTheTimeLimit, beforeArming: { Thread.sleep(forTimeInterval: 0.2) })
        let (initial, events) = await monitor.subscribe()
        #expect(initial.jobs.isEmpty)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        #expect(await waitFor { await pushes.last?.jobs.count == 1 })
        await monitor.shutdown()
    }

    /// #615: the last subscriber leaving while another `subscribe` still reads the store leaves the watch on, so the
    /// joining one gets the next change from the watch (the poll never fires here).
    @Test(.timeLimit(.minutes(1)))
    func theLastSubscriberLeavingWhileAnotherSubscribesKeepsTheWatch() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try rig.enqueue(in: rig.projectPath).release()
        let monitor = rig.monitor(poll: TestTiming.beyondTheTimeLimit)
        let (_, first) = await monitor.subscribe()
        let (_, leaving) = SlotRig.collect(first)
        // Holding the pool's flock stalls the next subscribe's store read on `io` (flock is per open file, so this
        // process's own second open blocks too).
        let lockPath = rig.store.root.appending(path: "pools/xcode/.lock").path
        let fd = Darwin.open(lockPath, O_RDWR | O_CLOEXEC)
        try #require(fd >= 0)
        var unlocked = false
        defer { if !unlocked { _ = Darwin.close(fd) } }
        try #require(flock(fd, LOCK_EX) == 0)
        async let joined = monitor.subscribe()
        #expect(await waitFor { await monitor.joiningCount == 1 })
        leaving.cancel()
        #expect(await waitFor { await monitor.subscriberCount() == 0 })
        _ = Darwin.close(fd)
        unlocked = true
        let (initial, events) = await joined
        #expect(initial.jobs.isEmpty)
        #expect(await monitor.isWatching)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        #expect(await waitFor { await pushes.last?.jobs.count == 1 })
        await monitor.shutdown()
    }

    /// A shutdown while a `subscribe` still reads the store: that call ends with a finished stream, registers nothing and
    /// leaves no watch behind.
    @Test(.timeLimit(.minutes(1)))
    func aShutdownWhileSubscribingEndsThatStreamAndStopsTheWatch() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try rig.enqueue(in: rig.projectPath).release()
        let monitor = rig.monitor(poll: TestTiming.beyondTheTimeLimit)
        let lockPath = rig.store.root.appending(path: "pools/xcode/.lock").path
        let fd = Darwin.open(lockPath, O_RDWR | O_CLOEXEC)
        try #require(fd >= 0)
        var unlocked = false
        defer { if !unlocked { _ = Darwin.close(fd) } }
        try #require(flock(fd, LOCK_EX) == 0)
        async let joined = monitor.subscribe()
        #expect(await waitFor { await monitor.joiningCount == 1 })
        await monitor.shutdown()
        _ = Darwin.close(fd)
        unlocked = true
        let (_, events) = await joined
        var ended = true
        for await _ in events { ended = false }
        #expect(ended, "the stream was finished without an element")
        #expect(await monitor.subscriberCount() == 0)
        #expect(await monitor.joiningCount == 0)
        #expect(await !monitor.isWatching)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPoolCreatedWhileSubscribedIsPickedUpByThePoll() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor(poll: .milliseconds(50))
        let (initial, events) = await monitor.subscribe()
        #expect(initial.pools.isEmpty)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        #expect(await waitFor { await pushes.last?.jobs.count == 1 })
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnchangedQueuePushesNothing() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        let monitor = rig.monitor(poll: .milliseconds(30))
        let (_, events) = await monitor.subscribe()
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(await pushes.items.isEmpty)
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func everySubscriberGetsTheChangeAndTheLastToLeaveStopsTheWatch() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        let (_, first) = await monitor.subscribe()
        let (_, second) = await monitor.subscribe()
        #expect(await monitor.subscriberCount() == 2)
        let (pushesA, taskA) = SlotRig.collect(first)
        let (pushesB, taskB) = SlotRig.collect(second)
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        #expect(await waitFor { await pushesA.last?.jobs.count == 1 })
        #expect(await waitFor { await pushesB.last?.jobs.count == 1 })
        taskA.cancel()
        #expect(await waitFor { await monitor.subscriberCount() == 1 })
        #expect(await monitor.isWatching)
        taskB.cancel()
        #expect(await waitFor { await monitor.subscriberCount() == 0 })
        #expect(await !monitor.isWatching)
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func prioritizeWritesThePriorityForTheSessionsRootAndReorders() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let first = try rig.enqueue(in: rig.projectPath, label: "home")
        defer { first.release() }
        let second = try rig.enqueue(in: rig.worktreePath, label: "wt")
        defer { second.release() }
        let monitor = rig.monitor(poll: .seconds(60))
        let (initial, events) = await monitor.subscribe()
        #expect(initial.jobs.map(\.label) == ["home", "wt"])
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }

        let before = Date()
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        // Pushed by prioritize itself, without waiting for the poll.
        #expect(await waitFor { await pushes.last?.jobs.map(\.label) == ["wt", "home"] })
        #expect(await pushes.last?.jobs.map(\.position) == [1, 2])
        let priority = try #require(try rig.store.snapshot().pools.first?.priority)
        #expect(priority.worktree == rig.worktreePath)
        #expect(abs(priority.until.timeIntervalSince(before) - 30 * 60) < 60)

        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 5))
        let homePriority = try #require(try rig.store.snapshot().pools.first?.priority)
        #expect(homePriority.worktree == rig.projectPath)
        #expect(abs(homePriority.until.timeIntervalSince(before) - 5 * 60) < 60)
        await monitor.shutdown()
    }

    /// Run next on a project-root job must not also move the project's nested worktree sessions' jobs ahead.
    @Test(.timeLimit(.minutes(1)))
    func aRootSessionsPriorityLeavesNestedWorktreeSessionsOut() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let nestedPath = rig.projectPath + "/.claude/worktrees/n"
        try FileManager.default.createDirectory(atPath: nestedPath, withIntermediateDirectories: true)
        let nested = Session(
            id: SessionID(host: HostID(rawValue: "t"), local: "nested"), projectID: rig.project.id, name: "nested",
            workspace: .worktree(path: nestedPath, branch: "n", baseRef: "main", owned: true), status: .idle,
            agents: [], createdAt: Date(), lastActivityAt: Date()
        )
        try await rig.state.insert(nested)
        let other = try rig.enqueue(in: rig.worktreePath, label: "other")
        defer { other.release() }
        let inNested = try rig.enqueue(in: nestedPath + "/App", label: "nested")
        defer { inNested.release() }
        let inRoot = try rig.enqueue(in: rig.projectPath + "/App", label: "root")
        defer { inRoot.release() }
        let monitor = rig.monitor(poll: .seconds(60))

        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        let pool = try #require(try rig.store.snapshot().pools.first)
        #expect(pool.priority?.worktree == rig.projectPath)
        #expect(pool.priority?.exclude == [nestedPath])
        // Waiting (the first is admitted by no one: all wait): root first, then by seq.
        #expect(pool.waiting.map(\.label) == ["root", "other", "nested"])

        // An archived nested session no longer owns its jobs: the root's priority covers them again.
        try await rig.state.updateSession(nested.id) { $0.status = .archived }
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(try rig.store.snapshot().pools.first?.priority?.exclude == nil)
        // A worktree session's priority has nothing nested.
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        #expect(try rig.store.snapshot().pools.first?.priority?.exclude == nil)
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func prioritizeRefusesUnknownAndArchivedSessionsAndNonPositiveMinutes() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        await expectCode(.notFound) {
            try await monitor.prioritize(SlotPrioritizeParams(sessionID: SessionID(host: HostID(rawValue: "t"), local: "nope")))
        }
        try await rig.state.updateSession(rig.worktree.id) { $0.status = .archived }
        do {
            try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        do {
            try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 0))
            Issue.record("expected invalidRequest")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        }
        #expect(try rig.store.snapshot().pools.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func prioritizeASessionWhoseWorktreeIsGoneStillWritesItsPath() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try FileManager.default.removeItem(atPath: rig.worktreePath)
        let monitor = rig.monitor()
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        let priority = try #require(try rig.store.snapshot().pools.first?.priority)
        #expect(priority.worktree == rig.worktreePath)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelSignalsTheLiveJobsPid() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        let recorder = SignalRecorder()
        let monitor = rig.monitor(signal: recorder)
        try await monitor.cancel(SlotCancelParams(jobID: "xcode:\(held.ticket.seq)"))
        #expect(recorder.calls.map(\.pid) == [getpid()])
        #expect(recorder.calls.map(\.signal) == [SIGTERM])
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelRefusesUnknownMalformedAndFinishedJobs() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let recorder = SignalRecorder()
        let monitor = rig.monitor(signal: recorder)
        let held = try rig.enqueue(in: rig.projectPath)
        let seq = held.ticket.seq
        for id in ["xcode:\(seq + 1)", "vm:\(seq)"] {
            await expectCode(.notFound) {
                try await monitor.cancel(SlotCancelParams(jobID: id))
            }
        }
        for id in ["xcode", "xcode:", ":1", "xcode:-1", "xcode:1x"] {
            do {
                try await monitor.cancel(SlotCancelParams(jobID: id))
                Issue.record("expected invalidRequest for \(id)")
            } catch let error as ProtocolError {
                #expect(error.code == .invalidRequest)
            }
        }
        // The pid may be recycled by now: the ticket is re-read, and a released one is never signalled.
        held.release()
        await expectCode(.notFound) {
            try await monitor.cancel(SlotCancelParams(jobID: "xcode:\(seq)"))
        }
        #expect(recorder.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelOfAProcessThatAlreadyExitedIsNotFound() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        let recorder = SignalRecorder(result: ESRCH)
        let monitor = rig.monitor(signal: recorder)
        do {
            try await monitor.cancel(SlotCancelParams(jobID: "xcode:\(held.ticket.seq)"))
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        #expect(recorder.calls.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnusableStoreReadsAsAnEmptyQueue() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let file = rig.temp.url.appending(path: "not-a-dir")
        try Data("x".utf8).write(to: file)
        let monitor = SlotMonitor(store: SlotStore(root: file.appending(path: "v1")), sessions: rig.state, pollInterval: .milliseconds(50))
        let (snapshot, _) = await monitor.subscribe()
        #expect(snapshot.pools.isEmpty && snapshot.jobs.isEmpty)
        await #expect(throws: ProtocolError.self) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:1")) }
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoreDeletedWhileSubscribedPushesAnEmptyQueue() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        let monitor = rig.monitor(poll: .milliseconds(50))
        let (initial, events) = await monitor.subscribe()
        #expect(initial.jobs.count == 1)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        // Detach atomically: path-based reads from the monitor's snapshots see ENOENT at once, instead of a half-deleted tree.
        let gone = rig.temp.url.appending(path: "gone-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: rig.store.root, to: gone)
        try FileManager.default.removeItem(at: gone)
        #expect(await waitFor { await pushes.last.map { $0.pools.isEmpty && $0.jobs.isEmpty } == true })
        // A store made again afterwards is watched again.
        let again = try rig.enqueue(in: rig.projectPath)
        defer { again.release() }
        #expect(await waitFor { await pushes.last?.jobs.count == 1 })
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownEndsEveryStreamAndLaterSubscribesEndAtOnce() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        let (_, events) = await monitor.subscribe()
        let ended = Task { for await _ in events {}; return true }
        await monitor.shutdown()
        #expect(await ended.value)
        #expect(await monitor.subscriberCount() == 0)
        #expect(await !monitor.isWatching)
        let (_, late) = await monitor.subscribe()
        for await _ in late { Issue.record("expected no push after shutdown") }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSignalFailureOtherThanNoSuchProcessIsAnInternalError() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.projectPath)
        defer { held.release() }
        let monitor = rig.monitor(signal: SignalRecorder(result: EPERM))
        await expectCode(.internalError) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:\(held.ticket.seq)")) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTicketClaimingPidOneIsNeverSignalled() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        // Pid liveness: `kill(1, 0)` fails with EPERM, so the ticket reads as live.
        let store = SlotStore(root: rig.store.root, liveness: .pidAlive)
        let tickets = store.root.appending(path: "pools/xcode/tickets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tickets.deletingLastPathComponent().appending(path: ".lock").path, contents: nil)  // like enqueue
        try Data(#"{"seq":5,"pid":1,"pool":"xcode"}"#.utf8).write(to: tickets.appending(path: "5-1.json"))
        #expect(try store.snapshot().pools.first?.waiting.map(\.pid) == [1])
        let recorder = SignalRecorder()
        let monitor = SlotMonitor(store: store, sessions: rig.state, signal: recorder.function)
        await expectCode(.notFound) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:5")) }
        #expect(recorder.calls.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func priorityMinutesAreClampedToADay() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        let before = Date()
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 100_000))
        let priority = try #require(try rig.store.snapshot().pools.first?.priority)
        #expect(abs(priority.until.timeIntervalSince(before) - 24 * 3_600) < 60)
        await expectCode(.invalidRequest) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: -5)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnusableStoreIsLoggedOnceUntilItReadsAgain() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let file = rig.temp.url.appending(path: "not-a-dir")
        try Data("x".utf8).write(to: file)
        let monitor = SlotMonitor(store: SlotStore(root: file.appending(path: "v1")), sessions: rig.state, pollInterval: .milliseconds(30))
        let (_, events) = await monitor.subscribe()
        let (_, task) = SlotRig.collect(events)
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await monitor.unusableReports == 1)
        // Readable again (a missing store is just empty), then unusable again: logged a second time.
        try FileManager.default.removeItem(at: file)
        try await Task.sleep(for: .milliseconds(300))
        try Data("x".utf8).write(to: file)
        #expect(await waitFor { await monitor.unusableReports == 2 })
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func sessionsArchivedOrCreatedAfterSubscribingAreRemapped() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let held = try rig.enqueue(in: rig.worktreePath)
        defer { held.release() }
        let monitor = rig.monitor(poll: .milliseconds(50))
        let (initial, events) = await monitor.subscribe()
        #expect(initial.jobs.first?.sessionID == rig.worktree.id)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        try await rig.state.updateSession(rig.worktree.id) { $0.status = .archived }
        #expect(await waitFor { await pushes.last.map { $0.jobs.first?.sessionID == nil } == true })
        let replacement = Session(
            id: SessionID(host: HostID(rawValue: "t"), local: "wt2"), projectID: rig.project.id, name: "wt2",
            workspace: .worktree(path: rig.worktreePath, branch: "b", baseRef: "main", owned: true), status: .idle,
            agents: [], createdAt: Date(), lastActivityAt: Date()
        )
        try await rig.state.insert(replacement)
        #expect(await waitFor { await pushes.last?.jobs.first?.sessionID == replacement.id })
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentFirstCallsResolveTheStoreOnce() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let resolutions = SlotCounter()
        let root = rig.store.root.path
        let monitor = SlotMonitor(environment: {
            resolutions.increment()
            try? await Task.sleep(for: .milliseconds(100))
            return ["XCSLOT_HOME": URL(fileURLWithPath: root).deletingLastPathComponent().path]
        }, sessions: rig.state)
        async let first = monitor.subscribe()
        async let second = monitor.subscribe()
        _ = await (first, second)
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(resolutions.value == 1)
        #expect(try rig.store.snapshot().pools.first?.priority?.worktree == rig.projectPath)
        await monitor.shutdown()
    }

    /// #696: budgets and the memory gate come from the injected environment (the one agents' xcslot runs under), not
    /// percolatord's own.
    @Test(.timeLimit(.minutes(1)))
    func budgetAndMemoryLevelComeFromTheInjectedEnvironment() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder")
        defer { holder.release() }
        #expect(try holder.tryAdmit(budget: 2, now: Date()) == .admitted)
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        defer { waiter.release() }
        let home = rig.store.root.deletingLastPathComponent().path
        let monitor = SlotMonitor(environment: {
            ["XCSLOT_HOME": home, "XCSLOT_BUDGET": "2", "XCSLOT_MEMORY_PRESSURE": "critical"]
        }, sessions: rig.state)
        let (snapshot, _) = await monitor.subscribe()
        #expect(snapshot.pools == [SlotPool(name: "xcode", budget: 2, used: 1)])
        #expect(snapshot.jobs.map(\.memoryWait) == [nil, .critical])
        await monitor.shutdown()
    }

    /// A monitor over a given store (tests) pins the level to normal: kernel pressure during a loaded run never adds pushes.
    @Test(.timeLimit(.minutes(1)))
    func aStoreMonitorPinsNormalPressure() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder")
        defer { holder.release() }
        #expect(try holder.tryAdmit(budget: 3, now: Date()) == .admitted)
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        defer { waiter.release() }
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "3", "XCSLOT_MEMORY_PRESSURE": "warn"])
        #expect(await monitor.subscribe().snapshot.jobs.map(\.memoryWait) == [nil, .warn])
        await monitor.shutdown()
        #expect(SlotMonitor.storeEnvironment["XCSLOT_MEMORY_PRESSURE"] == "normal")
    }

    @Test func livenessIsPidAliveOnlyWhenAsked() {
        #expect(SlotMonitor.liveness(environment: [:]) == .flock)
        #expect(SlotMonitor.liveness(environment: ["PERCOLATOR_SLOTS_PID_LIVENESS": "0"]) == .flock)
        #expect(SlotMonitor.liveness(environment: ["PERCOLATOR_SLOTS_PID_LIVENESS": "1"]) == .pidAlive)
    }
}
