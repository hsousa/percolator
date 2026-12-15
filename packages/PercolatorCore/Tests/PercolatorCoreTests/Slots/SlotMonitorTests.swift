import Darwin
import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// Snapshots a subscriber received.
actor SlotPushes {
    private(set) var items: [SlotSnapshot] = []
    func append(_ snapshot: SlotSnapshot) { items.append(snapshot) }
    var last: SlotSnapshot? { items.last }
}

/// A temp `xcslot` store and a state store with a project (root session `home`) and a worktree session `wt` outside it.
struct SlotRig {
    let temp: TempDir
    let store: FixtureSlotStore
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
        let store = FixtureSlotStore(home: temp.url.appending(path: "xcslot", directoryHint: .isDirectory))
        return SlotRig(
            temp: temp, store: store, state: state, project: project, home: home, worktree: worktree,
            projectPath: projectURL.path, worktreePath: worktreeURL.path
        )
    }

    /// `poll`: the session re-map tick (`xcslot watch` has its own).
    func monitor(poll: Duration = .milliseconds(100)) -> SlotMonitor {
        SlotMonitor(store: store, sessions: state, pollInterval: poll)
    }

    @discardableResult
    func enqueue(in path: String, label: String = "build", admitted: Bool = false) throws -> FixtureSlotStore.Ticket {
        try store.enqueue(worktree: path, label: label, admitted: admitted)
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

/// Waits (async, bounded by the test's time limit) until `process` has exited and been reaped; false once the limit
/// cancels the wait. Tests never call `waitUntilExit()`: it blocks a cooperative thread (the in-process daemon shares
/// the pool) and ignores time limits.
func slotExited(_ process: Process) async -> Bool {
    await waitFor { !process.isRunning }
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
        #expect(snapshot.jobs.map(\.id) == ["xcode:\(held.seq)"])
        #expect(snapshot.jobs.first?.sessionID == rig.worktree.id)
        #expect(snapshot.jobs.first?.state == .waiting && snapshot.jobs.first?.position == 1)
        #expect(snapshot.revision == 1)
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
        let first30 = try await rig.store.status().pools.first?.priority
        let priority = try #require(first30)
        #expect(priority.worktree == rig.worktreePath)
        #expect(abs(priority.until.timeIntervalSince(before) - 30 * 60) < 60)

        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id, minutes: 5))
        let second5 = try await rig.store.status().pools.first?.priority
        let homePriority = try #require(second5)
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
        let listed = try await rig.store.status().pools.first
        let pool = try #require(listed)
        #expect(pool.priority?.worktree == rig.projectPath)
        #expect(pool.priority?.exclude == [nestedPath])
        // Waiting (the first is admitted by no one: all wait): root first, then by seq.
        #expect(pool.waiting.map(\.label) == ["root", "other", "nested"])

        // An archived nested session no longer owns its jobs: the root's priority covers them again.
        try await rig.state.updateSession(nested.id) { $0.status = .archived }
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(try await rig.store.status().pools.first?.priority?.exclude == nil)
        // A worktree session's priority has nothing nested.
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        #expect(try await rig.store.status().pools.first?.priority?.exclude == nil)
        await monitor.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func prioritizeASessionWhoseWorktreeIsGoneStillWritesItsPath() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try FileManager.default.removeItem(atPath: rig.worktreePath)
        let monitor = rig.monitor()
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.worktree.id))
        let written = try await rig.store.status().pools.first?.priority
        #expect(written?.worktree == rig.worktreePath)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnusableStoreReadsAsAnEmptyQueue() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let file = rig.temp.url.appending(path: "not-a-dir")
        try Data("x".utf8).write(to: file)
        let monitor = SlotMonitor(store: FixtureSlotStore(home: file), sessions: rig.state, pollInterval: .milliseconds(50))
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
        // xcslot still lists `xcode` without a store (like `status`): the card stays, with nothing in it.
        #expect(await waitFor { await pushes.last.map { $0.pools.map(\.name) == ["xcode"] && $0.pools.allSatisfy { $0.used == 0 } && $0.jobs.isEmpty } == true })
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
    func concurrentFirstCallsResolveTheEnvironmentOnce() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let resolutions = SlotCounter()
        let variables = rig.store.environment()
        let monitor = SlotMonitor(environment: {
            resolutions.increment()
            try? await Task.sleep(for: .milliseconds(100))
            return variables
        }, sessions: rig.state, xcslot: try FixtureSlotStore.binary())
        async let first = monitor.subscribe()
        async let second = monitor.subscribe()
        _ = await (first, second)
        try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id))
        #expect(resolutions.value == 1)
        #expect(try await rig.store.status().pools.first?.priority?.worktree == rig.projectPath)
        await monitor.shutdown()
    }

    /// #696: budgets and the memory gate come from the injected environment (the one agents' xcslot runs under), not
    /// percolatord's own.
    @Test(.timeLimit(.minutes(1)))
    func budgetAndMemoryLevelComeFromTheInjectedEnvironment() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder", admitted: true)
        defer { holder.release() }
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        defer { waiter.release() }
        let monitor = SlotMonitor(
            store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "2", "XCSLOT_MEMORY_PRESSURE": "critical"])
        let (snapshot, events) = await monitor.subscribe()
        #expect(snapshot.pools == [SlotPool(
            name: "xcode", budget: 2, used: 1, coresPerBuild: "auto", cores: ProcessInfo.processInfo.activeProcessorCount)])
        #expect(snapshot.jobs.map(\.memoryWait) == [nil, .critical])
        // The eviction's question (#1305): the followed snapshot while someone follows the queue.
        #expect(await monitor.isHoldingForMemory())
        _ = events
        await monitor.shutdown()
        #expect(await !monitor.isHoldingForMemory())
    }

    /// #1305: with nobody following the queue, the eviction still gets a fresh reading (`xcslot status`), never the last
    /// snapshot.
    @Test(.timeLimit(.minutes(1)))
    func memoryHoldIsReadFreshWithoutASubscriber() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder", admitted: true)
        defer { holder.release() }
        let calm = SlotMonitor(store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "2"])
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        defer { waiter.release() }
        #expect(await !calm.isHoldingForMemory())
        await calm.shutdown()
        let pressed = SlotMonitor(
            store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "2", "XCSLOT_MEMORY_PRESSURE": "critical"])
        #expect(await pressed.subscriberCount() == 0)
        #expect(await pressed.isHoldingForMemory())
        #expect(await !pressed.isWatching)
        await pressed.shutdown()
        #expect(await !pressed.isHoldingForMemory())
    }

    /// #1366: whether the queue holds a job of a session (a held `unread` waits on it), waiting or running, read fresh
    /// without a subscriber and from the followed snapshot with one; another session's job doesn't count.
    @Test(.timeLimit(.minutes(1)))
    func aSessionsLiveJobIsSeenWaitingOrRunning() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "1"])
        #expect(await !monitor.hasLiveJob(of: rig.worktree.id))
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder", admitted: true)
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        #expect(await monitor.hasLiveJob(of: rig.home.id))
        #expect(await monitor.hasLiveJob(of: rig.worktree.id))
        waiter.release()
        #expect(await !monitor.hasLiveJob(of: rig.worktree.id))
        let (_, events) = await monitor.subscribe()
        #expect(await monitor.hasLiveJob(of: rig.home.id))
        #expect(await !monitor.hasLiveJob(of: rig.worktree.id))
        _ = events
        holder.release()
        await monitor.shutdown()
        #expect(await !monitor.hasLiveJob(of: rig.home.id))
    }

    /// #714: any job, waiting or running, of any session, keeps the Mac awake past a turn; read fresh without a
    /// subscriber and from the followed snapshot with one; none after shutdown.
    @Test(.timeLimit(.minutes(1)))
    func anyLiveJobIsSeenWaitingOrRunning() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, environment: ["XCSLOT_BUDGET": "1"])
        #expect(await !monitor.hasLiveJobs())
        let holder = try rig.enqueue(in: rig.projectPath, label: "holder", admitted: true)
        let waiter = try rig.enqueue(in: rig.worktreePath, label: "waiter")
        #expect(await monitor.hasLiveJobs())
        holder.release()
        #expect(await monitor.hasLiveJobs(), "the waiter still waits")
        waiter.release()
        #expect(await !monitor.hasLiveJobs())
        let again = try rig.enqueue(in: rig.worktreePath, label: "again", admitted: true)
        let (_, events) = await monitor.subscribe()
        #expect(await monitor.hasLiveJobs())
        _ = events
        again.release()
        await monitor.shutdown()
        #expect(await !monitor.hasLiveJobs())
    }

    @Test func onlyADebugDaemonAskedToGetsPidLiveness() {
        #expect(SlotMonitor.queueEnvironment(["XCSLOT_LIVENESS": "pid", "PATH": "/bin"]) == ["PATH": "/bin"])
        #expect(SlotMonitor.queueEnvironment(["PERCOLATOR_SLOTS_PID_LIVENESS": "0"])["XCSLOT_LIVENESS"] == nil)
        #expect(SlotMonitor.queueEnvironment(["PERCOLATOR_SLOTS_PID_LIVENESS": "1"])["XCSLOT_LIVENESS"] == "pid")
    }

    /// No bundled `xcslot`: an empty queue and refused requests, never a hang.
    @Test(.timeLimit(.minutes(1)))
    func withoutAnXcslotTheQueueIsEmptyAndRequestsFail() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        try rig.enqueue(in: rig.projectPath)
        let monitor = SlotMonitor(environment: { [:] }, sessions: rig.state, xcslot: nil)
        let (snapshot, _) = await monitor.subscribe()
        #expect(snapshot.pools.isEmpty && snapshot.jobs.isEmpty)
        await expectCode(.internalError) { try await monitor.prioritize(SlotPrioritizeParams(sessionID: rig.home.id)) }
        await expectCode(.internalError) { try await monitor.cancel(SlotCancelParams(jobID: "xcode:1")) }
        await expectCode(.internalError) { _ = try await monitor.followTimeline("xcode:1") }
        await expectCode(.internalError) { _ = try await monitor.timelines() }
        #expect(await monitor.ticketWorktrees() == nil)
        await monitor.shutdown()
    }
}
