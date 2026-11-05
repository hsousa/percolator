import Synchronization

/// A `stop` that never returns on its own (ignoring cancellation) until the test calls `release()`, which a test does in
/// a `defer` after its assertions. Holding the continuations, rather than dropping them, keeps the runtime from reporting
/// "leaked its continuation" (#298); releasing before the stop task even starts makes its `wait()` return at once.
final class HangingStop: Sendable {
    private struct State {
        var released = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state -> Bool in
                if state.released { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}
