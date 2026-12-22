import Synchronization
import Testing

/// #1525: `waitUntil` returns on state no observation reports (a `Mutex`), as well as on observed state.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WaitUntilTests {
    final class Flag: Sendable {
        private let state = Mutex((set: false, checks: 0))
        var checks: Int { state.withLock { $0.checks } }
        /// Counts the check.
        func check() -> Bool { state.withLock { $0.checks += 1; return $0.set } }
        func set() { state.withLock { $0.set = true } }
    }

    /// Set only after the wait has checked more often than its first look (no observation ever re-runs it).
    @Test func aChangeNothingObservesStillEndsTheWait() async {
        let flag = Flag()
        let flip = Task.detached {
            _ = await waitFor { flag.checks >= 3 }
            flag.set()
        }
        await waitUntil { flag.check() }
        #expect(flag.check())
        await flip.value
    }

    @Test func aCancelledWaitReturns() async {
        let waiting = Task { @MainActor in await waitUntil { false } }
        waiting.cancel()
        await waiting.value
    }
}
