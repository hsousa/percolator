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
        #expect(await waitFor { recorder.signals.last == SIGKILL })
        recorder.markGone()
        group.reaped(.signaled(SIGKILL))
        #expect(await untilCancelled(task) == .signaled(SIGKILL))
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
        // Marks this open file description, so a number reused by a parallel test's descriptor (even a recycled pipe
        // inode) is never mistaken for ours. `O_APPEND` does nothing on a pipe and nothing else sets it on one;
        // `F_SETNOSIGPIPE` was no mark: `ProcessRunner` and `ManagedProcess` set it on their stdin ends (#461).
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_APPEND)
    }

    /// As first seen with this inode, unmarked: a descriptor the scanner never touched.
    init(recorded fd: Int32, inode: UInt64) {
        self.fd = fd
        self.inode = inode
    }

    var isClosed: Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == inode else { return true }
        let flags = fcntl(fd, F_GETFL)
        return flags < 0 || flags & O_APPEND == 0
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

    /// Our number, closed, reused by a pipe whose (recycled) inode matches ours and that production marked as its own
    /// (`ProcessRunner`'s and `ManagedProcess`'s stdin write ends get `F_SETNOSIGPIPE`): still closed (#461).
    @Test func aReusedNumberOnAProductionMarkedRecycledPipeReadsAsClosed() {
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        defer { fds.forEach { close($0) } }
        #expect(fcntl(fds[1], F_SETNOSIGPIPE, 1) == 0)
        var info = stat()
        #expect(fstat(fds[1], &info) == 0)
        #expect(Seen(recorded: fds[1], inode: info.st_ino).isClosed)
        // Ours (marked when first seen) is open.
        #expect(!Seen(fds[0]).isClosed)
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

    /// Takes `gate` on another thread and returns once it holds it; signal the result to release it.
    private static func hold(_ gate: SpawnGate) -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            gate.withLock {
                entered.signal()
                release.wait()
            }
        }
        entered.wait()
        return release
    }

    /// Runs `operation` with a private gate held and bound as `SpawnGate.current`, waits until the operation blocks on
    /// it (the gate's `onWait`), checks it had not finished, then releases. Private, so no other test's spawn ever waits on
    /// it, and released as soon as the operation waits: no fixed window (#461).
    /// `saturating` > 0 first parks that many cooperative-pool tasks on a second held gate, as parallel tests waiting on
    /// a gate would; they hold the pool only until the operation waits.
    private func expectGated(saturating: Int = 0, _ operation: @escaping @Sendable () async -> Void) async {
        let events = Mutex<[String]>([])
        let finished = Atomic(false)
        let waiting = DispatchSemaphore(value: 0)
        let gate = SpawnGate(onWait: { waiting.signal() })
        let release = Self.hold(gate)
        let blocker = SpawnGate()
        let releaseBlocker = Self.hold(blocker)
        let blocked = (0 ..< saturating).map { _ in Task.detached { blocker.withLock {} } }
        // `operation` runs on its own thread, not the cooperative pool, which `saturating` may fill. An unstructured Task
        // keeps the test's task-locals (`SpawnGate.current`, and #expect/Issue.record attribute to the test).
        let executor = ThreadTaskExecutor()
        defer { executor.shutdown() }
        let task = SpawnGate.$current.withValue(gate) {
            Task(executorPreference: executor) {
                await operation()
                events.withLock { $0.append("operation finished") }
                finished.store(true, ordering: .releasing)
                waiting.signal() // an operation that never waited ends the wait now and fails below
            }
        }
        // Released from a dedicated thread: the cooperative pool may be full of blocked tasks until then.
        let finishedEarly = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                if waiting.wait(timeout: .now() + .seconds(30)) == .timedOut {
                    events.withLock { $0.append("never waited") }
                }
                let early = finished.load(ordering: .acquiring)
                events.withLock { $0.append("gate released") }
                release.signal()
                releaseBlocker.signal()
                continuation.resume(returning: early)
            }
        }
        await untilCancelled(task)
        for task in blocked { await untilCancelled(task) }
        #expect(!finishedEarly)
        #expect(events.withLock { $0 } == ["gate released", "operation finished"])
    }

    @Test func processRunnerWaitsForTheGate() async {
        await expectGated {
            let result = try? await ProcessRunner().run(Self.truePath, arguments: [], currentDirectory: nil)
            #expect(result?.status == 0)
        }
    }

    @Test func managedProcessLaunchWaitsForTheGate() async {
        await expectGated {
            guard let process = try? ManagedProcess.launch(Self.configuration(), registry: ProcessGroupRegistry()) else {
                Issue.record("launch failed")
                return
            }
            for await _ in process.output {}
            _ = await process.waitForExit()
        }
    }

    /// The gate is read before the hop to the run's own thread, where the task-local would read `shared`.
    @Test func simctlRunnerWaitsForTheGate() async {
        await expectGated {
            var runner = ProcessSimctlRunner()
            runner.executable = Self.truePath
            runner.prefixArguments = []
            #expect((try? await runner.run([])) != nil)
        }
    }

    /// An operation that never takes the gate fails `expectGated` at once instead of passing or waiting out a window.
    @Test func anUngatedOperationFailsTheGateCheck() async {
        await withKnownIssue {
            await expectGated {}
        }
    }

    /// A private gate leaves the shared one free: a spawn under `SpawnGate.shared` goes ahead while a test holds its own.
    @Test func aHeldPrivateGateNeverBlocksTheSharedOne() async throws {
        let release = Self.hold(SpawnGate())
        defer { release.signal() }
        #expect(SpawnGate.current === SpawnGate.shared)
        let result = try await ProcessRunner().run(Self.truePath, arguments: [], currentDirectory: nil)
        #expect(result.status == 0)
    }

    /// Every cooperative thread parked on a gate (more blocked tasks than the pool has threads) must not keep the gated
    /// operation from starting: the gate is released only once it waits, so the whole test process would stall (seen in
    /// full-package runs: 18 pool threads in `SpawnGate.makePipe`, mass test timeouts).
    @Test func aGatedLaunchStartsWhileEveryPoolThreadWaitsOnTheGate() async {
        await expectGated(saturating: 2 * ProcessInfo.processInfo.activeProcessorCount) {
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
