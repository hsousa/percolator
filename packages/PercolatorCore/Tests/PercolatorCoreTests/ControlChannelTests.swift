import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct ControlChannelTests {
    @Test(.timeLimit(.minutes(1)))
    func anAnswerBeforeTheAwaitIsKept() async {
        let channel = ControlChannel(clock: ManualClock())
        let id = await channel.newRequestID()
        await channel.resolve(id, .success(.string("ok")))
        #expect(await channel.await(id) == .success(.string("ok")))
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerAfterTheAwaitResumesIt() async {
        let clock = ManualClock()
        let channel = ControlChannel(clock: clock)
        let id = await channel.newRequestID()
        let waiting = Task { await channel.await(id) }
        // The await has armed its timeout once a sleeper is on the clock.
        await clock.waitForSleepers(1)
        await channel.resolve(id, .failure(ProviderFailure(message: "nope")))
        #expect(await waiting.value == .failure(ProviderFailure(message: "nope")))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownIDIsIgnored() async {
        let clock = ManualClock()
        let channel = ControlChannel(clock: clock)
        let id = await channel.newRequestID()
        await channel.resolve("percolator-ctl-999", .success(.string("stray")))
        let waiting = Task { await channel.await(id) }
        await clock.waitForSleepers(1)
        await channel.resolve(id, .success(.string("mine")))
        #expect(await waiting.value == .success(.string("mine")))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredRequestTimesOut() async {
        let clock = ManualClock()
        let channel = ControlChannel(timeout: .seconds(10), clock: clock)
        let id = await channel.newRequestID()
        let waiting = Task { await channel.await(id) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(9))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(await waiting.value == .failure(ProviderFailure(message: "timeout")))
        // A late answer for a timed-out request changes nothing.
        await channel.resolve(id, .success(.string("late")))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledAwaitReturnsAtOnceAndLaterAnswersAreIgnored() async {
        let clock = ManualClock()
        let channel = ControlChannel(clock: clock)
        let id = await channel.newRequestID()
        let waiting = Task { await channel.await(id) }
        await clock.waitForSleepers(1)
        waiting.cancel()
        #expect(await waiting.value == .failure(ProviderFailure(message: "cancelled")))
        await channel.resolve(id, .success(.string("late")))
    }

    @Test(.timeLimit(.minutes(1)))
    func failAllFailsEveryPendingRequestAndLaterOnes() async {
        let clock = ManualClock()
        let channel = ControlChannel(clock: clock)
        let first = await channel.newRequestID()
        let second = await channel.newRequestID()
        let waitingFirst = Task { await channel.await(first) }
        let waitingSecond = Task { await channel.await(second) }
        await clock.waitForSleepers(2)
        await channel.failAll("Claude exited")
        #expect(await waitingFirst.value == .failure(ProviderFailure(message: "Claude exited")))
        #expect(await waitingSecond.value == .failure(ProviderFailure(message: "Claude exited")))
        // A request awaited after the process is gone fails at once instead of waiting out the timeout.
        let third = await channel.newRequestID()
        #expect(await channel.await(third) == .failure(ProviderFailure(message: "Claude exited")))
    }

    @Test func idsAreUnique() async {
        let channel = ControlChannel()
        var ids: Set<String> = []
        for _ in 0 ..< 100 { ids.insert(await channel.newRequestID()) }
        #expect(ids.count == 100)
        #expect(ids.allSatisfy { $0.hasPrefix("percolator-ctl-") })
    }
}
