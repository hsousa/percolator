import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// `FSEventsWait.outcome` (#655): who a missing callback is blamed on. No stream here: the raw sightings and the
/// watcher's report are closures.
@Suite(.timeLimit(.minutes(1))) struct FSEventsWaitTests {
    @Test func aReportEndsTheWaitAfterRewritingUntilItCame() async throws {
        let writes = Atomic<Int>(0)
        let outcome = try await FSEventsWait.outcome(
            limit: .seconds(30), grace: .seconds(30), steady: .milliseconds(5), poll: .milliseconds(1),
            sightings: { 0 }, write: { _ in writes.add(1, ordering: .relaxed) }, until: { writes.load(ordering: .relaxed) >= 3 }
        )
        #expect(outcome == .reported)
        #expect(writes.load(ordering: .relaxed) == 3)
    }

    /// Nothing delivered to the raw stream either: fseventsd's blackout, not the watcher's miss, however long it lasts.
    @Test func nothingDeliveredWithinTheLimitIsUndelivered() async throws {
        let attempts = Mutex<[Int]>([])
        let outcome = try await FSEventsWait.outcome(
            limit: .milliseconds(50), grace: .seconds(30), steady: .milliseconds(5), poll: .milliseconds(1),
            sightings: { 4 }, write: { attempt in attempts.withLock { $0.append(attempt) } }, until: { false }
        )
        #expect(outcome == .undelivered)
        // It wrote at once and numbered the attempts (how many fit in 50 ms depends on the machine).
        let made = attempts.withLock { $0 }
        #expect(!made.isEmpty)
        #expect(made == Array(0 ..< made.count))
    }

    /// The raw stream saw the path and the watcher stayed silent for the grace: that one is ours, even far inside `limit`.
    /// From the sighting on it backs off (first rewrite 1 s later): events flow, and each one restarts a debounce window.
    @Test func aPathTheRawStreamSawButTheWatcherNeverReportedIsMissed() async throws {
        let writes = Atomic<Int>(0)
        let outcome = try await FSEventsWait.outcome(
            limit: .seconds(30), grace: .milliseconds(50), steady: .milliseconds(5), poll: .milliseconds(1),
            sightings: { writes.load(ordering: .relaxed) >= 2 ? 1 : 0 }, write: { _ in writes.add(1, ordering: .relaxed) },
            until: { false }
        )
        #expect(outcome == .missed)
        // The two steady writes before the sighting, none in the 50 ms grace after it.
        #expect(writes.load(ordering: .relaxed) == 2)
    }

    /// Sightings from before the wait (an earlier check's writes) don't start the grace: only a new one does.
    @Test func earlierSightingsDoNotCount() async throws {
        let outcome = try await FSEventsWait.outcome(
            limit: .milliseconds(50), grace: .milliseconds(1), steady: .milliseconds(5), poll: .milliseconds(1),
            sightings: { 7 }, write: { _ in }, until: { false }
        )
        #expect(outcome == .undelivered)
    }

    /// Once the raw stream has seen the path, `limit` no longer applies: the watcher gets the whole grace, even when its
    /// callback only comes well after `limit` has passed.
    @Test func afterASightingTheLimitNoLongerApplies() async throws {
        let began = ContinuousClock.now
        // The first call is the baseline; every later one sees the path, so the loop's first check already does.
        let calls = Atomic<Int>(0)
        let outcome = try await FSEventsWait.outcome(
            limit: .milliseconds(20), grace: .seconds(30), steady: .milliseconds(5), poll: .milliseconds(1),
            sightings: { calls.add(1, ordering: .relaxed).oldValue == 0 ? 0 : 1 }, write: { _ in },
            until: { ContinuousClock.now - began >= .milliseconds(100) }
        )
        #expect(outcome == .reported)
        #expect(ContinuousClock.now - began >= .milliseconds(100))
    }
}
