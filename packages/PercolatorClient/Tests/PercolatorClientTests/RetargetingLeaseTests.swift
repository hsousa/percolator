@testable import PercolatorClient
import PercolatorProtocol
import Testing

/// ADR 0016: one kept agent tab follows the agent it shows. The lease is taken in the body pass that first shows a key;
/// what would change observed state (a warm session shown again publishes, a release may stop one) waits for the next
/// main-actor turn.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct RetargetingLeaseTests {
    final class Probe: FollowingSession {
        var started = 0
        var stopped = 0
        var shown: [Bool] = []
        func start(after previous: Task<Void, Never>?) { started += 1 }
        func stop() async { stopped += 1 }
        func setShown(_ shown: Bool) { self.shown.append(shown) }
    }

    /// Runs scheduled work only when the test says so (the next main-actor turn in the app).
    @MainActor final class Turns {
        var queued: [@MainActor () -> Void] = []
        func schedule(_ work: @escaping @MainActor () -> Void) { queued.append(work) }
        func run() {
            let work = queued
            queued = []
            for job in work { job() }
        }
    }

    func registry(capacity: Int = 8) -> RefCountedSessions<Int, Probe> {
        RefCountedSessions(warmCapacity: capacity) { _ in Probe() }
    }

    @Test func theFirstKeyIsHeldAtOnce() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        let session = lease.session(for: 1, from: sessions)
        #expect(sessions.useCount(of: 1) == 1)
        #expect(session.started == 1)
        #expect(lease.key == 1)
        #expect(lease.session(for: 1, from: sessions) === session, "the same key takes no second use")
        #expect(sessions.useCount(of: 1) == 1)
        #expect(turns.queued.isEmpty, "a new session is shown from the start: nothing waits")
    }

    @Test func anotherKeyIsHeldAtOnceAndThePreviousReleasedNextTurn() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        _ = lease.session(for: 1, from: sessions)
        _ = lease.session(for: 2, from: sessions)
        #expect(sessions.useCount(of: 2) == 1)
        #expect(sessions.useCount(of: 1) == 1, "released only after the pass")
        turns.run()
        #expect(sessions.useCount(of: 1) == 0)
        #expect(sessions.warmKeys == [1])
        #expect(!sessions.isHeld(1))
        #expect(sessions.isHeld(2))
    }

    @Test func aWarmSessionShownAgainIsMarkedShownOnlyNextTurn() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        let first = lease.session(for: 1, from: sessions)
        _ = lease.session(for: 2, from: sessions)
        turns.run()
        #expect(first.shown == [false])
        let again = lease.session(for: 1, from: sessions)
        #expect(again === first, "the warm session")
        #expect(first.shown == [false], "never shown (it publishes) inside the pass")
        turns.run()
        #expect(first.shown == [false, true])
    }

    @Test func aShowForAUseAlreadyReleasedIsSkipped() {
        let turns = Turns()
        let sessions = registry()
        let warm = sessions.acquire(1)
        sessions.release(1)
        _ = sessions.acquire(1, showing: { turns.schedule($0) })
        sessions.release(1)
        turns.run()
        #expect(warm.shown == [false, false], "released before its turn: stays hidden")
    }

    @Test func switchingAwayAndBackInOnePassKeepsOneUseEach() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        let first = lease.session(for: 1, from: sessions)
        _ = lease.session(for: 2, from: sessions)
        #expect(lease.session(for: 1, from: sessions) === first)
        turns.run()
        #expect(sessions.useCount(of: 1) == 1)
        #expect(sessions.useCount(of: 2) == 0)
        #expect(sessions.warmKeys == [2])
        #expect(first.stopped == 0)
    }

    @Test func releaseDropsTheUseAtOnceAndKeepsTheSessionToShow() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        let session = lease.session(for: 1, from: sessions)
        lease.release()
        #expect(sessions.useCount(of: 1) == 0)
        #expect(!lease.isHeld)
        #expect(lease.shown === session, "the view still draws it until it is gone")
        lease.release()
        #expect(sessions.useCount(of: 1) == 0, "a second release is harmless")
        // Shown again (a tab moved back): the same key is taken again.
        #expect(lease.session(for: 1, from: sessions) === session)
        #expect(sessions.useCount(of: 1) == 1)
        turns.run()
        #expect(session.shown == [false, true])
    }

    @Test func reacquireTakesTheShownKeyAgainOnlyAfterARelease() {
        let turns = Turns()
        let sessions = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        lease.reacquire(from: sessions)
        #expect(sessions.useCount(of: 1) == 0, "nothing shown yet")
        _ = lease.session(for: 1, from: sessions)
        lease.reacquire(from: sessions)
        #expect(sessions.useCount(of: 1) == 1, "still held: no second use")
        lease.release()
        lease.reacquire(from: sessions)
        #expect(sessions.useCount(of: 1) == 1)
        #expect(lease.isHeld)
    }

    @Test func warmCapacityHoldsAcrossManySwitches() async {
        let turns = Turns()
        let sessions = registry(capacity: 2)
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        for key in 1 ... 5 {
            _ = lease.session(for: key, from: sessions)
            turns.run()
        }
        #expect(sessions.useCount(of: 5) == 1)
        #expect(sessions.warmKeys == [3, 4])
        for key in 1 ... 4 { #expect(!sessions.isHeld(key)) }
        lease.release()
        #expect(sessions.warmKeys == [4, 5])
        await sessions.settle()
    }

    /// A body pass after the view's last disappear takes a use no `onDisappear` will drop: the lease drops it when it goes.
    @Test func aLeaseGoneWhileHeldReleasesItsUse() {
        let sessions = registry()
        var lease: RetargetingLease<Int, Probe>? = RetargetingLease(schedule: { _ in })
        _ = lease?.session(for: 1, from: sessions)
        lease?.release()
        _ = lease?.session(for: 1, from: sessions) // the late pass
        #expect(sessions.useCount(of: 1) == 1)
        lease = nil // released on the main actor: its deinit runs here
        #expect(sessions.useCount(of: 1) == 0)
        #expect(sessions.warmKeys == [1])
    }

    /// A host scope swap hands the view another registry: the old use goes back where it came from.
    @Test func anotherRegistryReleasesToTheOldOne() {
        let turns = Turns()
        let old = registry()
        let new = registry()
        let lease = RetargetingLease<Int, Probe>(schedule: { turns.schedule($0) })
        let first = lease.session(for: 1, from: old)
        let second = lease.session(for: 1, from: new)
        #expect(first !== second)
        turns.run()
        #expect(old.useCount(of: 1) == 0)
        #expect(new.useCount(of: 1) == 1)
    }
}
