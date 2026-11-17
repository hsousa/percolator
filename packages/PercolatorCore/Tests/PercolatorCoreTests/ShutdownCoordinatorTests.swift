import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ShutdownCoordinatorTests {
    final class Codes: Sendable {
        let values = Mutex<[Int32]>([])
        func record(_ code: Int32) { values.withLock { $0.append(code) } }
        var all: [Int32] { values.withLock { $0 } }
    }

    private func waitUntil(_ condition: @Sendable () -> Bool) async {
        _ = await waitFor { condition() }
    }

    @Test(.timeLimit(.minutes(1))) func exitsZeroAfterStop() async {
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, stop: {}, exit: codes.record)
        coordinator.signalReceived()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [0])
    }

    @Test func aStartCancelledByABegunShutdownIsNotFatal() {
        struct Boom: Error {}
        // The exit closures record nothing: only the claim matters here.
        let idle = ShutdownCoordinator(timeout: 30, killGroups: {}, stop: {}, exit: { _ in })
        // No shutdown claimed: any failure, a stop or cancellation included, is the executable's to report.
        #expect(idle.isFatalStartFailure(DaemonError.stopped))
        #expect(idle.isFatalStartFailure(CancellationError()))
        #expect(idle.isFatalStartFailure(Boom()))
        let signalled = ShutdownCoordinator(timeout: 30, killGroups: {}, stop: {}, exit: { _ in })
        signalled.signalReceived()
        #expect(!signalled.isFatalStartFailure(DaemonError.stopped))
        #expect(!signalled.isFatalStartFailure(CancellationError()))
        #expect(signalled.isFatalStartFailure(DaemonError.alreadyStarted))
        #expect(signalled.isFatalStartFailure(Boom()))
        let requested = ShutdownCoordinator(timeout: 30, killGroups: {}, stop: {}, exit: { _ in })
        #expect(requested.requested(restart: false))
        #expect(!requested.isFatalStartFailure(DaemonError.stopped))
        #expect(!requested.isFatalStartFailure(CancellationError()))
        #expect(requested.isFatalStartFailure(Boom()))
    }

    @Test(.timeLimit(.minutes(1))) func stopThatNeverReturnsIsBoundedByTheWatchdog() async {
        let codes = Codes()
        let hang = HangingStop()
        defer { hang.release() }
        // Ignores cancellation and never returns: a task-group bound would hang here.
        let coordinator = ShutdownCoordinator(timeout: 0.2, killGroups: {}, stop: {
            await hang.wait()
        }, exit: codes.record)
        coordinator.signalReceived()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [1])
    }

    @Test(.timeLimit(.minutes(1))) func secondSignalForcesExitOne() async {
        let codes = Codes()
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, stop: {
            await hang.wait()
        }, exit: codes.record)
        coordinator.signalReceived()
        coordinator.signalReceived()
        #expect(codes.all == [1])
    }

    @Test(.timeLimit(.minutes(1))) func theWatchdogKillsLiveProcessGroupsBeforeExiting() async throws {
        let events = Mutex<[String]>([])
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 0.2, killGroups: { events.withLock { $0.append("kill") } }, stop: {
            await hang.wait()
        }, exit: { code in events.withLock { $0.append("exit \(code)") } })
        coordinator.signalReceived()
        await waitUntil { events.withLock { $0.count } >= 2 }
        #expect(events.withLock { $0 } == ["kill", "exit 1"])
    }

    @Test(.timeLimit(.minutes(1))) func aSecondSignalKillsGroupsToo() {
        let events = Mutex<[String]>([])
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: { events.withLock { $0.append("kill") } }, stop: {
            await hang.wait()
        }, exit: { code in events.withLock { $0.append("exit \(code)") } })
        coordinator.signalReceived()
        coordinator.signalReceived()
        #expect(events.withLock { $0 } == ["kill", "exit 1"])
    }

    @Test(.timeLimit(.minutes(1))) func aCleanStopDoesNotKillAnything() async {
        let killed = Mutex(false)
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: { killed.withLock { $0 = true } }, stop: {}, exit: codes.record)
        coordinator.signalReceived()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [0] && !killed.withLock { $0 })
    }

    @Test(.timeLimit(.minutes(1))) func aRequestedQuitExitsZeroAndARestartSeventyFive() async {
        for (restart, code) in [(false, Int32(0)), (true, ShutdownCoordinator.restartExitCode)] {
            let codes = Codes()
            let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .zero, stop: {}, exit: codes.record)
            #expect(coordinator.requested(restart: restart))
            coordinator.releaseRequested()
            await waitUntil { !codes.all.isEmpty }
            #expect(codes.all == [code])
        }
        #expect(ShutdownCoordinator.restartExitCode == 75)
    }

    @Test(.timeLimit(.minutes(1))) func aSecondRequestChangesNothing() async {
        let codes = Codes()
        let stops = Mutex(0)
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .zero, stop: { stops.withLock { $0 += 1 } }, exit: codes.record)
        #expect(coordinator.requested(restart: false))
        #expect(!coordinator.requested(restart: true))
        coordinator.releaseRequested()
        coordinator.releaseRequested()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [0])
        #expect(stops.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aRequestDuringASignalledShutdownChangesNothing() {
        let codes = Codes()
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .zero, stop: {
            await hang.wait()
        }, exit: codes.record)
        coordinator.signalReceived()
        #expect(!coordinator.requested(restart: true))
        #expect(codes.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aSignalAfterARequestForceExitsOne() {
        let events = Mutex<[String]>([])
        let hang = HangingStop()
        defer { hang.release() }
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: { events.withLock { $0.append("kill") } }, requestGrace: .zero, stop: {
            await hang.wait()
        }, exit: { code in events.withLock { $0.append("exit \(code)") } })
        #expect(coordinator.requested(restart: false))
        coordinator.releaseRequested()
        coordinator.signalReceived()
        #expect(events.withLock { $0 } == ["kill", "exit 1"])
    }

    /// A requested quit that hangs must not come back: launchd respawns only a non-zero exit.
    @Test(.timeLimit(.minutes(1))) func theWatchdogOfARequestExitsWithTheRequestedCode() async {
        for (restart, code) in [(false, Int32(0)), (true, Int32(75))] {
            let events = Mutex<[String]>([])
            let hang = HangingStop()
            defer { hang.release() }
            let coordinator = ShutdownCoordinator(timeout: 0.2, killGroups: { events.withLock { $0.append("kill") } }, requestGrace: .zero, stop: {
                await hang.wait()
            }, exit: { code in events.withLock { $0.append("exit \(code)") } })
            coordinator.requested(restart: restart)
            coordinator.releaseRequested()
            await waitUntil { events.withLock { $0.count } >= 2 }
            #expect(events.withLock { $0 } == ["kill", "exit \(code)"])
        }
    }

    /// The answer and the `daemon.stopping` notice go out before the connections close.
    @Test(.timeLimit(.minutes(1))) func theStopWaitsForTheGrace() async {
        let clock = ManualClock()
        let stops = Mutex(0)
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .milliseconds(200), clock: clock, stop: {
            stops.withLock { $0 += 1 }
        }, exit: codes.record)
        coordinator.requested(restart: false)
        coordinator.releaseRequested()
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(199))
        #expect(clock.sleeperCount == 1 && stops.withLock { $0 } == 0)
        clock.advance(by: .milliseconds(1))
        await waitUntil { !codes.all.isEmpty }
        #expect(stops.withLock { $0 } == 1 && codes.all == [0])
    }

    /// The grace runs from the release (after the notice), not from the claim.
    @Test(.timeLimit(.minutes(1))) func theStopDoesNotBeginBeforeTheRelease() async throws {
        let stops = Mutex(0)
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .zero, stop: { stops.withLock { $0 += 1 } }, exit: codes.record)
        #expect(coordinator.requested(restart: false))
        try await Task.sleep(for: .milliseconds(150))  // a stop that ignored the release would have run by now
        #expect(stops.withLock { $0 } == 0 && codes.all.isEmpty)
        coordinator.releaseRequested()
        await waitUntil { !codes.all.isEmpty }
        #expect(stops.withLock { $0 } == 1 && codes.all == [0])
    }

    @Test func releaseWithoutARequestDoesNothing() async throws {
        let stops = Mutex(0)
        let coordinator = ShutdownCoordinator(timeout: 30, killGroups: {}, requestGrace: .zero, stop: { stops.withLock { $0 += 1 } }, exit: { _ in })
        coordinator.releaseRequested()
        try await Task.sleep(for: .milliseconds(100))
        #expect(stops.withLock { $0 } == 0)
    }
}
