import Observation

/// Suspends until `condition` holds: re-checked whenever an observed property it reads changes, and polled
/// besides (every 10 ms), so a condition on state that isn't observable (a `Mutex`, a fake's counter) can't wait forever
/// for a change it never hears of (#1525). Returns early once the test is cancelled (its time limit).
@MainActor
func waitUntil(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
    while true {
        let (wake, waker) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let holds = withObservationTracking { condition() } onChange: { waker.yield() }
        if holds || Task.isCancelled { return }
        // The poll: a change no observation reports wakes the next check all the same.
        let poll = Task {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            waker.yield()
        }
        // Ends at the first wake, or at once when the test is cancelled (then the loop's check returns).
        for await _ in wake { break }
        poll.cancel()
    }
}
