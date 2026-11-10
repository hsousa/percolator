import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Records every kill(2) call; probes (signal 0) report "no such process" once `gone` is set.
private final class KillRecorder: Sendable {
    private let state = Mutex<(calls: [Int32], targets: [pid_t], gone: Bool)>(([], [], false))

    func kill(_ target: pid_t, _ signal: Int32) -> Int32 {
        let gone = state.withLock { state -> Bool in
            if signal != 0 {
                state.calls.append(signal)
                state.targets.append(target)
            }
            return state.gone
        }
        if gone {
            errno = ESRCH
            return -1
        }
        return 0
    }

    func markGone() { state.withLock { $0.gone = true } }
    /// Real signals only (probes excluded).
    var signals: [Int32] { state.withLock { $0.calls } }
    /// The kill(2) target of each real signal (negative = the group).
    var targets: [pid_t] { state.withLock { $0.targets } }
}

@Suite(.timeLimit(.minutes(1))) struct ProcessGroupTests {
    private func makeGroup(_ recorder: KillRecorder, registry: ProcessGroupRegistry) -> ProcessGroup {
        ProcessGroup(pid: 424_242, registry: registry, kill: { recorder.kill($0, $1) })
    }

    @Test func signalIsRefusedAfterTheGroupIsGoneAndUnregisters() {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        #expect(registry.live == [424_242])
        recorder.markGone()
        group.reaped(.exited(0))
        #expect(group.isGone)
        #expect(group.termination == .exited(0))
        #expect(registry.live.isEmpty)
        #expect(group.signal(SIGTERM) == false)
        #expect(recorder.signals.isEmpty)
    }

    @Test func signalReachesALiveGroup() {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        #expect(group.signal(SIGHUP))
        #expect(recorder.signals == [SIGHUP])
        #expect(!group.isGone)
    }

    @Test func signalLeaderReachesOnlyTheUnreapedLeader() {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        #expect(group.signalLeader(SIGTERM))
        #expect(recorder.signals == [SIGTERM])
        #expect(recorder.targets == [424_242], "the leader's pid, not the group")
        // Reaped: its pid may be reused, so it is never signalled again (members surviving or not).
        group.reaped(.exited(0))
        #expect(!group.isGone)
        #expect(group.signalLeader(SIGTERM) == false)
        #expect(recorder.signals == [SIGTERM])
    }

    @Test func terminateAfterExitReturnsImmediatelyAndSendsNothing() async {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        recorder.markGone()
        group.reaped(.signaled(SIGKILL))
        let beforeKill = Mutex(false)
        let result = await group.terminate(grace: .seconds(30), beforeKill: { beforeKill.withLock { $0 = true } })
        #expect(result == .signaled(SIGKILL))
        #expect(recorder.signals.isEmpty)
        #expect(!beforeKill.withLock { $0 })
    }

    @Test func terminateSendsSignalsInOrderThenKillsAfterGrace() async {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        let order = Mutex<[String]>([])
        let task = Task {
            await group.terminate(signals: [SIGHUP, SIGTERM], grace: .milliseconds(30), beforeKill: {
                order.withLock { $0.append("beforeKill:\(recorder.signals)") }
            })
        }
        // The group never empties on its own: it dies only once SIGKILL has been recorded.
        let deadline = ContinuousClock.now + .seconds(60)
        while recorder.signals.last != SIGKILL, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(recorder.signals.last == SIGKILL)
        recorder.markGone()
        group.reaped(.signaled(SIGKILL))
        #expect(await task.value == .signaled(SIGKILL))
        #expect(recorder.signals == [SIGHUP, SIGTERM, SIGKILL])
        #expect(order.withLock { $0 } == ["beforeKill:[\(SIGHUP), \(SIGTERM)]"])
        #expect(registry.live.isEmpty)
    }

    @Test func groupGoneFlipsOnceAndUnregistersOnce() {
        let registry = ProcessGroupRegistry()
        let recorder = KillRecorder()
        let group = makeGroup(recorder, registry: registry)
        recorder.markGone()
        #expect(group.signal(SIGTERM) == false)
        #expect(group.isGone)
        // Re-registering the id (as a new group would) must not be undone by a late second reap.
        registry.register(424_242)
        group.reaped(.exited(0))
        #expect(registry.live == [424_242])
    }
}

/// A descriptor as first seen, identified by number and pipe identity (a pipe's inode is unique), so a number
/// that a test running in parallel has since reused for something else still counts as "ours is closed".
private struct Seen: Sendable {
    let fd: Int32
    let inode: UInt64

    init(_ fd: Int32) {
        self.fd = fd
        var info = stat()
        inode = fstat(fd, &info) == 0 ? info.st_ino : 0
        // Marks this open file description, so a number reused by a parallel test's descriptor is never mistaken for ours.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    var isClosed: Bool {
        var info = stat()
        return fstat(fd, &info) != 0 || info.st_ino != inode || fcntl(fd, F_GETNOSIGPIPE) != 1
    }
}

private func seen(_ fds: [Int32]) -> [Seen] { fds.map(Seen.init) }

private struct Injected: Error {}

/// Serialised to limit descriptor-number reuse within this suite; `Seen` identifies descriptors robustly across suites.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SpawnHardeningTests {
    static let shell = URL(fileURLWithPath: "/bin/sh")
    static let truePath = URL(fileURLWithPath: "/usr/bin/true")
    static let root = URL(fileURLWithPath: "/")

    static func configuration(directory: URL = root) -> ProcessConfiguration {
        ProcessConfiguration(executable: shell, arguments: ["-c", "true"], environment: [:], currentDirectory: directory)
    }

    @Test func spawnFailureClosesEveryDescriptor() {
        let reported = Mutex<[Seen]>([])
        do {
            _ = try ManagedProcess.launch(Self.configuration(directory: URL(fileURLWithPath: "/nonexistent-percolator-dir")), registry: ProcessGroupRegistry(), onPipes: { fds in reported.withLock { $0 = seen(fds) } })
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnFailed(errno: ENOENT))
        }
        let fds = reported.withLock { $0 }
        #expect(fds.count == 6)
        #expect(fds.allSatisfy { $0.isClosed })
    }

    @Test(arguments: [1, 2, 3])
    func failureAfterPipeNClosesEverythingOpenedSoFar(failAfter: Int) {
        let reported = Mutex<[Seen]>([])
        let calls = Mutex(0)
        do {
            _ = try ManagedProcess.launch(Self.configuration(), registry: ProcessGroupRegistry(), onPipes: { fds in
                reported.withLock { $0 = seen(fds) }
                if calls.withLock({ $0 += 1; return $0 }) == failAfter { throw Injected() }
            })
            Issue.record("launch should have failed")
        } catch {
            #expect(error is Injected)
        }
        let fds = reported.withLock { $0 }
        #expect(fds.count == failAfter * 2)
        #expect(fds.allSatisfy { $0.isClosed })
    }

    @Test func missingExecutableThrowsENOENTAndClosesDescriptors() {
        let configuration = ProcessConfiguration(executable: URL(fileURLWithPath: "/nonexistent/percolator-binary"), arguments: [], environment: [:], currentDirectory: Self.root)
        let reported = Mutex<[Seen]>([])
        do {
            _ = try ManagedProcess.launch(configuration, registry: ProcessGroupRegistry(), onPipes: { fds in reported.withLock { $0 = seen(fds) } })
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnFailed(errno: ENOENT))
        }
        #expect(reported.withLock { $0 }.allSatisfy { $0.isClosed })
    }

    @Test func successfulLaunchClosesEveryDescriptorOnceTheProcessIsDone() async throws {
        let reported = Mutex<[Seen]>([])
        let process = try ManagedProcess.launch(Self.configuration(), registry: ProcessGroupRegistry(), onPipes: { fds in reported.withLock { $0 = seen(fds) } })
        for await _ in process.output {}
        _ = await process.waitForExit()
        process.closeInput()
        let fds = reported.withLock { $0 }
        #expect(fds.count == 6)
        #expect(fds.allSatisfy { $0.isClosed })
    }

    /// Takes the gate on another thread and returns once it holds it; signal the result to release it.
    private static func holdGate() -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            SpawnGate.withLock {
                entered.signal()
                release.wait()
            }
        }
        entered.wait()
        return release
    }

    /// Holds the gate on another thread, runs `operation`, and checks it could not finish before the gate was released.
    /// `operation` must call its `started` argument right before the gated call; the 500 ms negative window opens only then,
    /// so an operation that is slow to begin cannot pass vacuously (a gated operation never wins the race).
    /// `saturating` > 0 first parks that many cooperative-pool tasks on the held gate, as parallel tests spawning do.
    private func expectGated(saturating: Int = 0, _ operation: @escaping @Sendable (_ started: @Sendable () -> Void) async -> Void) async {
        let release = Self.holdGate()
        let blocked = (0 ..< saturating).map { _ in Task.detached { SpawnGate.withLock {} } }
        let events = Mutex<[String]>([])
        let finished = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        // `operation` runs on its own thread, not the cooperative pool: while the gate is held, parallel tests reaching it
        // (any spawn, `ProcessRunner`'s pipes) park pool threads; once all are parked a pool task never starts, the release
        // below waits out its 60 s, and the whole test process stalls (mass time-limit failures in full-package runs).
        // An unstructured Task keeps the test's task-locals, so #expect/Issue.record inside `operation` attribute to it.
        let executor = ThreadTaskExecutor()
        defer { executor.shutdown() }
        let task = Task(executorPreference: executor) {
            await operation { started.signal() }
            events.withLock { $0.append("operation finished") }
            finished.signal()
        }
        // The release happens on a dedicated thread, not after resuming on the cooperative pool or on a global dispatch
        // queue: parallel tests blocked on the gate can occupy every cooperative thread, and with enough of them the
        // global queue's worker limit is reached too, so nothing would ever run the release.
        let finishedEarly = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                if started.wait(timeout: .now() + .seconds(60)) == .timedOut {
                    events.withLock { $0.append("never started") }
                }
                let early = finished.wait(timeout: .now() + .milliseconds(500)) == .success
                events.withLock { $0.append("gate released") }
                release.signal()
                continuation.resume(returning: early)
            }
        }
        await task.value
        for task in blocked { await task.value }
        #expect(!finishedEarly)
        #expect(events.withLock { $0 } == ["gate released", "operation finished"])
    }

    @Test func processRunnerWaitsForTheGate() async {
        await expectGated { started in
            started()
            let result = try? await ProcessRunner().run(Self.truePath, arguments: [], currentDirectory: nil)
            #expect(result?.status == 0)
        }
    }

    @Test func managedProcessLaunchWaitsForTheGate() async {
        await expectGated { started in
            started()
            guard let process = try? ManagedProcess.launch(Self.configuration(), registry: ProcessGroupRegistry()) else {
                Issue.record("launch failed")
                return
            }
            for await _ in process.output {}
            _ = await process.waitForExit()
        }
    }

    /// Every cooperative thread parked on the gate (more blocked tasks than the pool has threads) must not keep the gated
    /// operation from starting: the gate is released only once it has, so the whole test process would stall for the
    /// 60 s `started` timeout (seen in full-package runs: 18 pool threads in `SpawnGate.makePipe`, mass test timeouts).
    @Test func aGatedLaunchStartsWhileEveryPoolThreadWaitsOnTheGate() async {
        await expectGated(saturating: 2 * ProcessInfo.processInfo.activeProcessorCount) { started in
            started()
            guard let process = try? ManagedProcess.launch(Self.configuration(), registry: ProcessGroupRegistry()) else {
                Issue.record("launch failed")
                return
            }
            for await _ in process.output {}
            _ = await process.waitForExit()
        }
    }

    @Test func concurrentSpawnsAllSucceed() async throws {
        let registry = ProcessGroupRegistry()
        let reported = Mutex<[Seen]>([])
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 40 {
                group.addTask {
                    // `onPipes` reports cumulatively after each pipe; the last call lists all six.
                    let own = Mutex<[Seen]>([])
                    guard let process = try? ManagedProcess.launch(Self.configuration(), registry: registry, onPipes: { fds in
                        own.withLock { $0 = seen(fds) }
                    }) else {
                        Issue.record("launch failed")
                        return
                    }
                    reported.withLock { $0 += own.withLock { $0 } }
                    for await _ in process.output {}
                    _ = await process.waitForExit()
                }
                group.addTask {
                    let result = try? await ProcessRunner().run(Self.truePath, arguments: [], currentDirectory: nil)
                    #expect(result?.status == 0)
                }
            }
        }
        let fds = reported.withLock { $0 }
        #expect(fds.count == 40 * 6)
        // The stdin write end closes in ManagedProcess.deinit, which can run just after waitForExit returns (a reader thread may
        // hold the last reference), so poll; a genuinely leaked descriptor stays open and fails after the timeout.
        #expect(await TerminalProbe.eventually { fds.allSatisfy { $0.isClosed } })
        // A group the kernel hasn't finished emptying when its leader is reaped is unregistered by the reaper's next
        // recheck (`ProcessGroup.emptyRecheckInterval`), not at once.
        #expect(await TerminalProbe.eventually { registry.live.isEmpty })
    }
}
