import Foundation
import Synchronization
import Testing
import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LaunchdSelfRestartTests {
    final class Recorder: Sendable {
        let calls = Mutex<[[String]]>([])
        let codes = Mutex<[Int32]>([])
        func launchctl(_ arguments: [String], status: Int32 = 0) -> Int32 {
            calls.withLock { $0.append(arguments) }
            return status
        }
        func terminate(_ code: Int32) { codes.withLock { $0.append(code) } }
        var allCalls: [[String]] { calls.withLock { $0 } }
        var allCodes: [Int32] { codes.withLock { $0 } }
    }

    private static let label = "com.example.label"
    private static let kickstart = ["kickstart", "-k", "gui/501/com.example.label"]

    private func make(
        _ recorder: Recorder, target: String? = "gui/501/com.example.label", timeout: TimeInterval = 5, status: Int32 = 0
    ) -> LaunchdSelfRestart {
        LaunchdSelfRestart(target: target, timeout: timeout, launchctl: { recorder.launchctl($0, status: status) })
    }

    // MARK: target

    @Test func targetIsNilWhenParentIsNotLaunchd() {
        #expect(LaunchdSelfRestart.target(environment: ["XPC_SERVICE_NAME": Self.label], parentPID: 4242, uid: 501, launchAgent: true) == nil)
    }

    @Test func targetIsNilWithoutAUsableLabel() {
        #expect(LaunchdSelfRestart.target(environment: [:], parentPID: 1, uid: 501, launchAgent: true) == nil)
        #expect(LaunchdSelfRestart.target(environment: ["XPC_SERVICE_NAME": ""], parentPID: 1, uid: 501, launchAgent: true) == nil)
        #expect(LaunchdSelfRestart.target(environment: ["XPC_SERVICE_NAME": "0"], parentPID: 1, uid: 501, launchAgent: true) == nil)
    }

    @Test func targetIsTheGuiDomainLabelWhenLaunchdIsTheParent() {
        #expect(
            LaunchdSelfRestart.target(environment: ["XPC_SERVICE_NAME": Self.label], parentPID: 1, uid: 501, launchAgent: true)
                == "gui/501/com.example.label"
        )
    }

    /// A daemon detached from a terminal can have launchd as parent and still carry the terminal app's label: without
    /// the LaunchAgent's `--menu-bar` it must never kickstart (that would restart the terminal app).
    @Test func targetIsNilOutsideTheLaunchAgent() {
        let environment = ["XPC_SERVICE_NAME": "application.com.mitchellh.ghostty.1.2"]
        #expect(LaunchdSelfRestart.target(environment: environment, parentPID: 1, uid: 501, launchAgent: false) == nil)
    }

    // MARK: exit

    @Test(.timeLimit(.minutes(1))) func restartKickstartsTheJobThenTerminates() {
        let recorder = Recorder()
        make(recorder).exit(code: ShutdownCoordinator.restartExitCode, terminate: recorder.terminate)
        #expect(recorder.allCalls == [Self.kickstart])
        #expect(recorder.allCodes == [75])
    }

    @Test(.timeLimit(.minutes(1))) func quitAndForcedExitsNeverRunLaunchctl() {
        let recorder = Recorder()
        let restart = make(recorder)
        restart.exit(code: 0, terminate: recorder.terminate)
        restart.exit(code: 1, terminate: recorder.terminate)
        #expect(recorder.allCalls.isEmpty)
        #expect(recorder.allCodes == [0, 1])
    }

    @Test(.timeLimit(.minutes(1))) func quitDoesNotConsumeTheRestartAttempt() {
        let recorder = Recorder()
        let restart = make(recorder)
        restart.exit(code: 0, terminate: recorder.terminate)
        restart.exit(code: 75, terminate: recorder.terminate)
        #expect(recorder.allCalls == [Self.kickstart])
    }

    @Test(.timeLimit(.minutes(1))) func restartWithoutATargetSkipsLaunchd() {
        let recorder = Recorder()
        make(recorder, target: nil).exit(code: 75, terminate: recorder.terminate)
        #expect(recorder.allCalls.isEmpty)
        #expect(recorder.allCodes == [75])
    }

    @Test(.timeLimit(.minutes(1))) func failingLaunchctlStillTerminatesWithTheRestartCode() {
        let recorder = Recorder()
        make(recorder, status: 113).exit(code: 75, terminate: recorder.terminate)
        #expect(recorder.allCalls == [Self.kickstart])
        #expect(recorder.allCodes == [75])
    }

    @Test(.timeLimit(.minutes(1))) func hangingLaunchctlIsBoundedByTheTimeout() {
        let recorder = Recorder()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let restart = LaunchdSelfRestart(target: "gui/501/x", timeout: 0.1, launchctl: { _ in
            release.wait()
            return 0
        })
        let started = ContinuousClock.now
        restart.exit(code: 75, terminate: recorder.terminate)
        #expect(recorder.allCodes == [75])
        // launchctl never returns on its own: only the 0.1 s timeout ends the wait.
        #expect(ContinuousClock.now - started < TestTiming.prompt)
    }

    @Test(.timeLimit(.minutes(1))) func repeatedRestartExitsRunLaunchctlOnce() {
        let recorder = Recorder()
        let restart = make(recorder)
        restart.exit(code: 75, terminate: recorder.terminate)
        restart.exit(code: 75, terminate: recorder.terminate)
        #expect(recorder.allCalls == [Self.kickstart])
        #expect(recorder.allCodes == [75, 75])
    }

    /// The watchdog's and the stop's `exit(75)` can race: the later one must not end the process (and launchd's job
    /// with it) while the first one's kickstart is still in flight.
    @Test(.timeLimit(.minutes(1))) func aLaterRestartExitWaitsForTheKickstartInFlight() async {
        let recorder = Recorder()
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let restart = LaunchdSelfRestart(target: "gui/501/x", timeout: 30, launchctl: { arguments in
            _ = recorder.launchctl(arguments)
            entered.withLock { $0 = true }
            release.wait()
            return 0
        })
        Thread.detachNewThread { restart.exit(code: 75, terminate: recorder.terminate) }
        _ = await waitFor { entered.withLock { $0 } }
        Thread.detachNewThread { restart.exit(code: 75, terminate: recorder.terminate) }
        #expect(await staysFalse(for: .milliseconds(300)) { !recorder.allCodes.isEmpty })
        release.signal()
        _ = await waitFor { recorder.allCodes.count >= 2 }
        #expect(recorder.allCodes == [75, 75])
        #expect(recorder.allCalls.count == 1)
    }

    /// A later exit waits only until the first attempt's deadline, never longer.
    @Test(.timeLimit(.minutes(1))) func aLaterRestartExitIsBoundedByTheFirstAttemptsDeadline() async throws {
        let recorder = Recorder()
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let restart = LaunchdSelfRestart(target: "gui/501/x", timeout: 0.3, launchctl: { _ in
            entered.withLock { $0 = true }
            release.wait()
            return 0
        })
        Thread.detachNewThread { restart.exit(code: 75, terminate: recorder.terminate) }
        _ = await waitFor { entered.withLock { $0 } }
        // On its own thread: `exit` blocks its caller, which must not be a cooperative one.
        let took = Mutex<Duration?>(nil)
        Thread.detachNewThread {
            let started = ContinuousClock.now
            restart.exit(code: 75, terminate: recorder.terminate)
            took.withLock { $0 = ContinuousClock.now - started }
        }
        _ = await waitFor { took.withLock { $0 } != nil }
        // launchctl never returns on its own: only the first attempt's 0.3 s deadline ends the wait.
        #expect(try #require(took.withLock { $0 }) < TestTiming.prompt)
        _ = await waitFor { recorder.allCodes.count >= 2 }
        #expect(recorder.allCodes == [75, 75])
    }

    @Test(.timeLimit(.minutes(1))) func concurrentRestartExitsRunLaunchctlOnce() async {
        let recorder = Recorder()
        let restart = make(recorder)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 8 {
                group.addTask { restart.exit(code: 75, terminate: recorder.terminate) }
            }
        }
        #expect(recorder.allCalls == [Self.kickstart])
        #expect(recorder.allCodes == Array(repeating: 75, count: 8))
    }
}
