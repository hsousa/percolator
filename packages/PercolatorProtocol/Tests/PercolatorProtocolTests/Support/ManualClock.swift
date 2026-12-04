import Foundation

/// A clock that only moves when a test advances it. `waitForSleepers` lets a test wait until code under test is
/// actually sleeping, so advancing can't race its registration.
final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: Int
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var nextID = 0
    private var sleepers: [Sleeper] = []
    private var cancelledEarly = Set<Int>()
    private var waiters: [(id: Int, isReady: ([Instant]) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
    private var cancelledWaiters = Set<Int>()

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                var ready: [CheckedContinuation<Void, Never>] = []
                var immediate: (any Error)?
                var done = false
                lock.withLock {
                    if cancelledEarly.remove(id) != nil {
                        immediate = CancellationError()
                    } else if deadline <= current {
                        done = true
                    } else {
                        sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                        let deadlines = sleepers.map(\.deadline)
                        ready = waiters.filter { $0.isReady(deadlines) }.map(\.continuation)
                        waiters.removeAll { $0.isReady(deadlines) }
                    }
                }
                if let immediate { continuation.resume(throwing: immediate) } else if done { continuation.resume() }
                ready.forEach { $0.resume() }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                if let index = sleepers.firstIndex(where: { $0.id == id }) { return sleepers.remove(at: index) }
                cancelledEarly.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock { () -> [Sleeper] in
            current = current.advanced(by: duration)
            let due = sleepers.filter { $0.deadline <= current }
            sleepers.removeAll { $0.deadline <= current }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }

    /// Returns once at least `count` tasks are sleeping on this clock, or as soon as the calling task is cancelled (a
    /// timed-out test then fails on its next expectation instead of hanging).
    func waitForSleepers(_ count: Int = 1) async {
        await waitForSleepers { $0.count >= count }
    }

    /// Returns once a task sleeps until at most `duration` from now: the timer that replaced a later one, not the later
    /// one still cancelling (#1138). Cancellation as `waitForSleepers(_:)`.
    func waitForSleeper(dueWithin duration: Duration) async {
        let due = now.advanced(by: duration)
        await waitForSleepers { deadlines in deadlines.contains { $0 <= due } }
    }

    private func waitForSleepers(until isReady: @escaping ([Instant]) -> Bool) async {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = lock.withLock { () -> Bool in
                    if isReady(sleepers.map(\.deadline)) || cancelledWaiters.remove(id) != nil { return true }
                    waiters.append((id, isReady, continuation))
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let index = waiters.firstIndex(where: { $0.id == id }) { return waiters.remove(at: index).continuation }
                cancelledWaiters.insert(id)
                return nil
            }
            waiter?.resume()
        }
    }

    var sleeperCount: Int { lock.withLock { sleepers.count } }
}
