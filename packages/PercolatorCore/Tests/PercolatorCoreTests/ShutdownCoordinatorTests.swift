import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite struct ShutdownCoordinatorTests {
    final class Codes: Sendable {
        let values = Mutex<[Int32]>([])
        func record(_ code: Int32) { values.withLock { $0.append(code) } }
        var all: [Int32] { values.withLock { $0 } }
    }

    private func waitUntil(_ condition: @Sendable () -> Bool) async {
        for _ in 0 ..< 400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1))) func exitsZeroAfterStop() async {
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, stop: {}, exit: codes.record)
        coordinator.signalReceived()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [0])
    }

    @Test(.timeLimit(.minutes(1))) func stopThatNeverReturnsIsBoundedByTheWatchdog() async {
        let codes = Codes()
        // Ignores cancellation and never returns: a task-group bound would hang here.
        let coordinator = ShutdownCoordinator(timeout: 0.2, stop: {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        }, exit: codes.record)
        coordinator.signalReceived()
        await waitUntil { !codes.all.isEmpty }
        #expect(codes.all == [1])
    }

    @Test(.timeLimit(.minutes(1))) func secondSignalForcesExitOne() async {
        let codes = Codes()
        let coordinator = ShutdownCoordinator(timeout: 30, stop: {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        }, exit: codes.record)
        coordinator.signalReceived()
        coordinator.signalReceived()
        #expect(codes.all == [1])
    }
}
