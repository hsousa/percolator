import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// The activity-driven foreground-program check (#1392): pokes (terminal output or input) coalesce into at most one
/// check per interval, a poke during a wait or a check leads to one more, and an idle terminal is never checked.
@Suite(.timeLimit(.minutes(1))) struct ForegroundProgramProbeTests {
    final class Counter: Sendable {
        let value = Mutex(0)
        func bump() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }
    }

    @Test func idleIsNeverChecked() async {
        let clock = ManualClock()
        let checks = Counter()
        let probe = ForegroundProgramProbe(interval: .milliseconds(500), clock: clock) { checks.bump() }
        defer { probe.cancel() }
        #expect(await staysFalse(for: .milliseconds(50)) { clock.sleeperCount > 0 })
        #expect(checks.count == 0)
    }

    @Test func aBurstOfPokesIsOneCheckAfterTheInterval() async {
        let clock = ManualClock()
        let checks = Counter()
        let probe = ForegroundProgramProbe(interval: .milliseconds(500), clock: clock) { checks.bump() }
        defer { probe.cancel() }
        for _ in 0..<100 { probe.poke() }
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(499))
        #expect(checks.count == 0)
        clock.advance(by: .milliseconds(1))
        #expect(await waitFor { checks.count == 1 })
        // Nothing new: the probe disarms instead of sleeping again.
        #expect(await waitFor { !probe.isArmed })
        #expect(clock.sleeperCount == 0)
        #expect(checks.count == 1)
    }

    @Test func aPokeAfterTheCheckArmsTheNextOne() async {
        let clock = ManualClock()
        let checks = Counter()
        let probe = ForegroundProgramProbe(interval: .milliseconds(500), clock: clock) { checks.bump() }
        defer { probe.cancel() }
        probe.poke()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await waitFor { checks.count == 1 && !probe.isArmed })
        probe.poke()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await waitFor { checks.count == 2 })
    }

    @Test func aPokeDuringTheCheckGetsATrailingCheck() async {
        let clock = ManualClock()
        let checks = Counter()
        let entered = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        let probe = ForegroundProgramProbe(interval: .milliseconds(500), clock: clock) {
            checks.bump()
            if checks.count == 1 {
                entered.continuation.yield()
                var iterator = release.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
        }
        defer { probe.cancel() }
        probe.poke()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        var enteredIterator = entered.stream.makeAsyncIterator()
        _ = await enteredIterator.next()
        // Output while the first check runs: its result may already be stale.
        probe.poke()
        release.continuation.yield()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await waitFor { checks.count == 2 && !probe.isArmed })
    }

    @Test func cancelStopsAWaitingCheckAndIgnoresLaterPokes() async {
        let clock = ManualClock()
        let checks = Counter()
        let probe = ForegroundProgramProbe(interval: .milliseconds(500), clock: clock) { checks.bump() }
        probe.poke()
        await clock.waitForSleepers(1)
        probe.cancel()
        #expect(await waitFor { clock.sleeperCount == 0 })
        probe.poke()
        clock.advance(by: .seconds(5))
        #expect(await staysFalse(for: .milliseconds(50)) { checks.count > 0 || clock.sleeperCount > 0 })
    }
}
