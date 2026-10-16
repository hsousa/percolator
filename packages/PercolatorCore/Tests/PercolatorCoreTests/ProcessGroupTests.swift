import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Records every kill(2) call; probes (signal 0) report "no such process" once `gone` is set.
final class KillRecorder: Sendable {
    private let state = Mutex<(calls: [Int32], gone: Bool)>(([], false))

    func kill(_ target: pid_t, _ signal: Int32) -> Int32 {
        let gone = state.withLock { state -> Bool in
            if signal != 0 { state.calls.append(signal) }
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
}

func openDescriptors() -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? [])
}

/// True once fewer than `attempts` descriptors opened since `baseline` are still open. Every leaking attempt leaves at
/// least one descriptor behind, so a leak of any kind shows as `attempts` or more, while other suites running in
/// parallel only ever hold a handful of unrelated, short-lived ones. Waits (up to 10 s) for those to close.
func descriptorsReturn(to baseline: Set<String>, attempts: Int) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
        if openDescriptors().subtracting(baseline).count < attempts { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@Suite struct ProcessGroupTests {
    func makeGroup(_ recorder: KillRecorder, registry: ProcessGroupRegistry) -> ProcessGroup {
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
        while recorder.signals.last != SIGKILL { await Task.yield() }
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

@Suite(.serialized) struct SpawnHardeningTests {
    static let shell = URL(fileURLWithPath: "/bin/sh")

    @Test func spawnFailureLeaksNoDescriptor() async {
        let missing = URL(fileURLWithPath: "/nonexistent-percolator-dir")
        func attempt() {
            do {
                _ = try ManagedProcess.launch(ProcessConfiguration(executable: Self.shell, arguments: ["-c", "true"], environment: [:], currentDirectory: missing), registry: ProcessGroupRegistry())
                Issue.record("launch should have failed")
            } catch let error as ManagedProcessError {
                #expect(error == .spawnFailed(errno: ENOENT))
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
        attempt() // warm any lazily opened descriptors
        let before = openDescriptors()
        for _ in 0 ..< 100 { attempt() }
        #expect(await descriptorsReturn(to: before, attempts: 100))
    }

    @Test func missingExecutableThrowsENOENT() {
        let configuration = ProcessConfiguration(executable: URL(fileURLWithPath: "/nonexistent/percolator-binary"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/"))
        do {
            _ = try ManagedProcess.launch(configuration, registry: ProcessGroupRegistry())
            Issue.record("launch should have failed")
        } catch {
            #expect(error as? ManagedProcessError == .spawnFailed(errno: ENOENT))
        }
    }

    @Test func concurrentSpawnsLeakNoDescriptor() async throws {
        let registry = ProcessGroupRegistry()
        let configuration = ProcessConfiguration(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/"))
        // Warm up.
        let warm = try ManagedProcess.launch(configuration, registry: registry)
        _ = await warm.waitForExit()
        for await _ in warm.output {}
        let before = openDescriptors()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 40 {
                group.addTask {
                    guard let process = try? ManagedProcess.launch(configuration, registry: registry) else {
                        Issue.record("launch failed")
                        return
                    }
                    for await _ in process.output {}
                    _ = await process.waitForExit()
                }
                group.addTask {
                    let result = try? await ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil)
                    #expect(result?.status == 0)
                }
            }
        }
        #expect(await descriptorsReturn(to: before, attempts: 80))
        #expect(registry.live.isEmpty)
    }
}
