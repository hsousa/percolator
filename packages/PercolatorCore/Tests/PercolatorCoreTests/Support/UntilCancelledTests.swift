import Foundation
import Synchronization
import Testing

/// `untilCancelled` ends a test's wait at its time limit even when the awaited work never observes cancellation (#460).
@Suite(.timeLimit(.minutes(1)))
struct UntilCancelledTests {
    /// A wait cancellation can't reach: a continuation nobody resumes until `release`.
    final class Parked: Sendable {
        private let parked = Mutex<CheckedContinuation<Int, Never>?>(nil)
        func wait() async -> Int { await withCheckedContinuation { continuation in parked.withLock { $0 = continuation } } }
        var isParked: Bool { parked.withLock { $0 != nil } }
        func release(_ value: Int) { parked.withLock { $0.take() }?.resume(returning: value) }
    }

    @Test func aWaitThatIgnoresCancellationEndsWhenTheCallerIsCancelled() async throws {
        let parked = Parked()
        let caller = Task { await untilCancelled { await parked.wait() } }
        #expect(await waitFor { parked.isParked })
        caller.cancel()
        #expect(await caller.value == nil)
        parked.release(1) // the abandoned wait still finishes without trouble
    }

    @Test func aFinishedWaitReturnsItsValue() async throws {
        let parked = Parked()
        let caller = Task { await untilCancelled { await parked.wait() } }
        #expect(await waitFor { parked.isParked })
        parked.release(7)
        #expect(await caller.value == 7)
    }

    @Test func anAlreadyCancelledCallerReturnsAtOnce() async throws {
        let parked = Parked()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await untilCancelled { await parked.wait() }
        }
        #expect(await caller.value == nil)
        _ = await waitFor { parked.isParked }
        parked.release(0)
    }

    @Test func aTaskValueIsAwaitedUnlessCancelledAndItsErrorRethrown() async throws {
        struct Failed: Error {}
        let failing = Task<Int, any Error> { throw Failed() }
        await #expect(throws: Failed.self) { _ = try await untilCancelled(failing) }

        let parked = Parked()
        let never = Task<Int, Never> { await parked.wait() }
        let caller = Task { await untilCancelled(never) }
        #expect(await waitFor { parked.isParked })
        caller.cancel()
        #expect(await caller.value == nil)
        #expect(never.isCancelled)
        parked.release(2)
    }
}
