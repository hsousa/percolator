import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The idle compaction timer (#449): when it arms, when it fires, what cancels it.
@Suite(.timeLimit(.minutes(1))) struct IdleCompactorTests {
    private static let start = Date(timeIntervalSince1970: 1_792_000_000)
    private static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    private static let other = AgentID(host: HostID(rawValue: "test"), local: "a2")

    /// Collects the agents the compactor fires for.
    private actor Fired {
        private(set) var agents: [AgentID] = []
        func add(_ agent: AgentID) { agents.append(agent) }
    }

    private func compactor(clock: ManualClock, now: Date = start) async -> (IdleCompactor, Fired) {
        let fired = Fired()
        let compactor = IdleCompactor(clock: clock, now: { now })
        await compactor.setHandler { await fired.add($0) }
        return (compactor, fired)
    }

    @Test func itFiresAtNinetyPercentOfTheHourTTLAfterTheTurnEnded() async throws {
        let clock = ManualClock()
        let (compactor, fired) = await compactor(clock: clock)
        let arming = await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 200_000)
        #expect(arming == .armed(firesAt: Self.start.addingTimeInterval(3240)))
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3240) - .milliseconds(1))
        #expect(await fired.agents.isEmpty)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        #expect(await TerminalProbe.eventually { await fired.agents == [Self.agent] })
        #expect(await compactor.armedAgents.isEmpty, "a fired timer is gone")
    }

    @Test func aTurnThatEndedEarlierFiresSooner() async throws {
        let clock = ManualClock()
        // The turn ended 50 minutes before now: 4 minutes of the 54 are left.
        let (compactor, fired) = await compactor(clock: clock, now: Self.start.addingTimeInterval(3000))
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 250_000).isArmed)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(240))
        #expect(await TerminalProbe.eventually { await fired.agents == [Self.agent] })
    }

    /// Each not-armed answer names its reason (#757: logged, so a session that wasn't compacted says why afterwards).
    @Test(arguments: [
        (ttl: Int?.some(300), context: Int?.some(500_000), reason: IdleCompactor.NotArmed.cacheTTL(300)),
        (ttl: nil, context: 500_000, reason: .cacheTTL(nil)),
        (ttl: 3600, context: 199_999, reason: .context(199_999)),
        (ttl: 3600, context: nil, reason: .context(nil)),
    ])
    func itDoesntArmWithoutTheHourTTLOrEnoughContext(_ input: (ttl: Int?, context: Int?, reason: IdleCompactor.NotArmed)) async throws {
        let clock = ManualClock()
        let (compactor, _) = await compactor(clock: clock)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: input.ttl, contextTokens: input.context) == .notArmed(input.reason))
        #expect(await compactor.armedAgents.isEmpty)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aFireTimeAlreadyPastArmsNothing() async throws {
        let clock = ManualClock()
        let (compactor, _) = await compactor(clock: clock, now: Self.start.addingTimeInterval(3240))
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000)
            == .notArmed(.firePassed(Self.start.addingTimeInterval(3240))))
        #expect(clock.sleeperCount == 0)
    }

    @Test func outcomesReadAsLogLines() {
        let fire = Date(timeIntervalSince1970: 1_792_003_240)
        #expect(IdleCompactor.Arming.armed(firesAt: fire).description == "armed, fires at 2026-10-14T18:40:40Z")
        #expect(IdleCompactor.Arming.notArmed(.cacheTTL(nil)).description == "not armed: no cache TTL (needs 3600 s)")
        #expect(IdleCompactor.Arming.notArmed(.cacheTTL(300)).description == "not armed: cache TTL 300 s (needs 3600 s)")
        #expect(IdleCompactor.Arming.notArmed(.context(nil)).description == "not armed: no context usage (needs 200000 tokens)")
        #expect(IdleCompactor.Arming.notArmed(.context(150_000)).description == "not armed: context 150000 tokens (needs 200000)")
        #expect(IdleCompactor.Arming.notArmed(.firePassed(fire)).description == "not armed: fire time 2026-10-14T18:40:40Z already passed")
    }

    @Test func cancelStopsTheTimerAndLeavesOthers() async throws {
        let clock = ManualClock()
        let (compactor, fired) = await compactor(clock: clock)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        #expect(await compactor.arm(Self.other, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        await clock.waitForSleepers(2)
        await compactor.cancel(Self.agent)
        #expect(await compactor.armedAgents == [Self.other])
        clock.advance(by: .seconds(3240))
        #expect(await TerminalProbe.eventually { await fired.agents == [Self.other] })
        #expect(await fired.agents == [Self.other], "the cancelled agent never fires")
    }

    @Test func armingAgainReplacesTheTimer() async throws {
        let clock = ManualClock()
        let (compactor, fired) = await compactor(clock: clock)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        await clock.waitForSleepers(1)
        // A later turn ended 10 minutes on: its timer replaces the first.
        #expect(await compactor.arm(Self.agent, endedAt: Self.start.addingTimeInterval(600), cacheTTL: 3600, contextTokens: 300_000).isArmed)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3240))
        #expect(await fired.agents.isEmpty, "the first timer was replaced")
        clock.advance(by: .seconds(600))
        #expect(await TerminalProbe.eventually { await fired.agents == [Self.agent] })
    }

    @Test func aNonQualifyingArmCancelsTheEarlierTimer() async throws {
        let clock = ManualClock()
        let (compactor, _) = await compactor(clock: clock)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 300, contextTokens: 300_000).isArmed == false)
        #expect(await compactor.armedAgents.isEmpty)
    }

    @Test func cancelAllStopsEveryTimer() async throws {
        let clock = ManualClock()
        let (compactor, fired) = await compactor(clock: clock)
        #expect(await compactor.arm(Self.agent, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        #expect(await compactor.arm(Self.other, endedAt: Self.start, cacheTTL: 3600, contextTokens: 300_000).isArmed)
        await clock.waitForSleepers(2)
        await compactor.cancelAll()
        #expect(await compactor.armedAgents.isEmpty)
        clock.advance(by: .seconds(3600))
        #expect(await fired.agents.isEmpty)
    }
}
