import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Usage limits on agents (#138): set from Claude's output, cleared by the next turn, the reset passing, or a restart after it.
@Suite(.timeLimit(.minutes(1))) struct AgentSupervisorLimitTests {
    private static let resetEpoch = Int(ManagerFixture.now.timeIntervalSince1970) + 3600
    private static var reset: Date { Date(timeIntervalSince1970: TimeInterval(resetEpoch)) }
    private static let sessionLimit = AgentLimit(kind: .session, resetsAt: reset, overageAvailable: false)

    private func storedLimit(_ f: ManagerFixture, _ session: Session) async -> AgentLimit? {
        await f.store.session(session.id)?.agents[0].limit
    }

    /// One turn that hits the session limit (Claude's rate limit event, then its 429 result), then a turn that works.
    private func limitThenTextTurn(resetsAt: Int = resetEpoch) -> [String] {
        [
            "#await", FakeLine.initialize(),
            FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: resetsAt),
            FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: resetsAt),
            FakeLine.limitResult(text: "You've hit your limit", status: 429),
        ] + FakeLine.textTurn(reply: "Back")
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitIsKeptOnTheAgentWithoutFailingTheSessionAndTheNextTurnClearsIt() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(limitThenTextTurn())
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        // The limit is recorded before the turn ends: the session that goes back to idle already carries it. The 429 result
        // (no reset in its text) doesn't overwrite what the rate limit event said.
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        var ended: Session?
        while ended == nil, let event = await events.next() {
            if case let .sessionUpserted(upserted) = event.event, upserted.id == session.id, upserted.status == .idle, upserted.agents[0].turn == nil {
                ended = upserted
            }
        }
        #expect(ended?.agents[0].limit == Self.sessionLimit)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].limit == Self.sessionLimit)
        #expect(stored.status == .idle)
        #expect(stored.agents[0].lastExit == nil)
        #expect(stored.unread)
        #expect(await f.agents.limitTimerCount == 1)

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "again"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await storedLimit(f, session) == nil)
        #expect(await f.agents.limitTimerCount == 0)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func theResetPassingClearsTheLimitAndPublishesIt() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue(limitThenTextTurn())
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await storedLimit(f, session) == Self.sessionLimit)

        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3599))
        #expect(await storedLimit(f, session) == Self.sessionLimit)
        clock.advance(by: .seconds(1))
        // #1399: kept through the resume grace (clients stop showing it at the reset).
        #expect(await staysFalse(for: .milliseconds(100)) { await storedLimit(f, session) == nil })
        clock.advance(by: AgentSupervisor.limitResumeGrace)
        var cleared = false
        while !cleared, let event = await events.next() {
            if case let .sessionUpserted(upserted) = event.event, upserted.id == session.id, upserted.agents[0].limit == nil { cleared = true }
        }
        #expect(cleared)
        #expect(await storedLimit(f, session) == nil)
        #expect(await TerminalProbe.eventually { await f.agents.limitTimerCount == 0 })
        await f.agents.stop([session.agents[0].id])
    }

    @Test func aNewerLimitReplacesTheOlderOneAndItsTimer() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let first = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        let second = AgentLimit(kind: .weekly, resetsAt: ManagerFixture.now.addingTimeInterval(120))
        await f.agents.recordForTesting(.limitReached(first), agent: agent, session: session.id)
        await clock.waitForSleepers(1)
        await f.agents.recordForTesting(.limitReached(second), agent: agent, session: session.id)
        // The first timer is cancelled (it leaves the clock) and the second sleeps.
        #expect(await TerminalProbe.eventually { clock.sleeperCount == 1 })
        #expect(await f.agents.limitTimerCount == 1)

        clock.advance(by: .seconds(60))
        #expect(await storedLimit(f, session) == second)
        clock.advance(by: .seconds(60) + AgentSupervisor.limitResumeGrace)
        #expect(await TerminalProbe.eventually { await storedLimit(f, session) == nil })
    }

    @Test func anExpiryOnlyClearsTheLimitItWasFor() async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let old = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        let newer = AgentLimit(kind: .weekly, resetsAt: ManagerFixture.now.addingTimeInterval(120))
        await f.agents.recordForTesting(.limitReached(newer), agent: agent, session: session.id)
        await f.agents.expireLimit(old, agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == newer)
        await f.agents.expireLimit(newer, agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == nil)
    }

    @Test func aLimitWithoutAResetGetsAFallbackTimerAndAPastResetClearsAtOnce() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .other)), agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == AgentLimit(kind: .other))
        #expect(await f.agents.limitTimerCount == 1)

        // A past reset of the same kind clears it (another kind would leave it: `aPastResetClearsOnlyALimitOfItsOwnKind`).
        let past = AgentLimit(kind: .other, resetsAt: ManagerFixture.now)
        await f.agents.recordForTesting(.limitReached(past), agent: agent, session: session.id)
        #expect(await TerminalProbe.eventually { await storedLimit(f, session) == nil })
    }

    @Test func aLimitWithoutAResetKeepsTheActiveOnesResetAndKind() async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let weekly = AgentLimit(kind: .weekly, resetsAt: ManagerFixture.now.addingTimeInterval(600), overageAvailable: true)
        await f.agents.recordForTesting(.limitReached(weekly), agent: agent, session: session.id)
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .other)), agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == weekly)
        // The same kind keeps the reset too, and takes what it says about overage.
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .weekly, overageAvailable: false)), agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == AgentLimit(kind: .weekly, resetsAt: weekly.resetsAt, overageAvailable: false))
        #expect(await f.agents.limitTimerCount == 1)
        // Another known kind is another limit: it replaces the stored one whole.
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .session)), agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == AgentLimit(kind: .session))
        #expect(await f.agents.limitTimerCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitWithoutAResetClearsAfterFiveHours() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let limit = AgentLimit(kind: .weekly)
        await f.agents.recordForTesting(.limitReached(limit), agent: session.agents[0].id, session: session.id)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5 * 3600 - 1))
        #expect(await storedLimit(f, session) == limit)
        clock.advance(by: .seconds(1))
        #expect(await TerminalProbe.eventually { await storedLimit(f, session) == nil })
        #expect(await TerminalProbe.eventually { await f.agents.limitTimerCount == 0 })
    }

    @Test(.timeLimit(.minutes(1)))
    /// #646: the expiry no longer waits on disk: a refused write clears the limit all the same and the store's own retry
    /// writes it once disk takes it.
    func anExpiryClearsTheLimitEvenWhileDiskRefusesIt() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        await f.agents.recordForTesting(.limitReached(limit), agent: session.agents[0].id, session: session.id)
        await clock.waitForSleepers(1)
        let directory = f.paths.projectDirectory(session.projectID)
        #expect(chmod(directory.path, 0o500) == 0)
        defer { _ = chmod(directory.path, 0o700) }
        clock.advance(by: .seconds(60) + AgentSupervisor.limitResumeGrace)

        #expect(await TerminalProbe.eventually { await storedLimit(f, session) == nil })
        #expect(await f.agents.limitTimerCount == 0, "nothing left to retry here")
        #expect(chmod(directory.path, 0o700) == 0)
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.agents[0].limit == nil)
    }

    @Test func anExpiryLeavesAnArchivedSessionAlone() async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        try await f.store.updateSession(session.id) { $0.agents[0].limit = limit; $0.status = .archived }
        #expect(await f.agents.expireLimit(limit, agent: session.agents[0].id, session: session.id))
        #expect(await storedLimit(f, session) == limit)
    }

    @Test func switchingTheSessionsAccountClearsItsLimitsAndTimers() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        await f.agents.recordForTesting(.limitReached(limit), agent: session.agents[0].id, session: session.id)
        await clock.waitForSleepers(1)
        #expect(await f.agents.limitTimerCount == 1)

        let updated = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))
        #expect(updated.agents[0].limit == nil)
        #expect(await storedLimit(f, session) == nil)
        #expect(await f.agents.limitTimerCount == 0)
        #expect(await TerminalProbe.eventually { clock.sleeperCount == 0 })
    }

    @Test(arguments: [(AccountID?.none, AccountID?.none), (Account.defaultID, nil), ("work", "work")])
    func theLimitNamesTheSessionsPinnedAccount(_ pin: AccountID?, _ expected: AccountID?) async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].accountID = pin }
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .weekly)), agent: session.agents[0].id, session: session.id)
        #expect(await storedLimit(f, session) == AgentLimit(kind: .weekly, accountID: expected))
    }

    @Test func anArchivedSessionGetsNoLimit() async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.status = .archived }
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        await f.agents.recordForTesting(.limitReached(limit), agent: session.agents[0].id, session: session.id)
        #expect(await storedLimit(f, session) == nil)
        #expect(await f.agents.limitTimerCount == 0)
    }

    @Test func startupClearsPastLimitsAndArmsTimersForTheRest() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let past = try await f.rootSession(named: "past")
        let future = try await f.manager.createSession(SessionCreateParams(projectID: past.projectID, name: "future", workspace: .root)).session
        let unknown = try await f.manager.createSession(SessionCreateParams(projectID: past.projectID, name: "unknown", workspace: .root)).session
        let ahead = AgentLimit(kind: .weekly, resetsAt: ManagerFixture.now.addingTimeInterval(90))
        // Past its reset and the resume grace (#1399; one within the grace stays: `AutoResumeOnLimitTests`).
        try await f.store.updateSession(past.id) { $0.agents[0].limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(-61)) }
        try await f.store.updateSession(future.id) { $0.agents[0].limit = ahead }
        try await f.store.updateSession(unknown.id) { $0.agents[0].limit = AgentLimit(kind: .other) }

        await f.agents.restoreLimits()
        #expect(await storedLimit(f, past) == nil)
        #expect(await storedLimit(f, future) == ahead)
        // No reset time: its age is unknown, so a restart clears it.
        #expect(await storedLimit(f, unknown) == nil)
        #expect(await f.agents.limitTimerCount == 1)
        // Persisted: what a restart reads.
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(past.id)?.agents[0].limit == nil)
        #expect(await reloaded.session(future.id)?.agents[0].limit == ahead)
        #expect(await reloaded.session(unknown.id)?.agents[0].limit == nil)

        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(90) + AgentSupervisor.limitResumeGrace)
        #expect(await TerminalProbe.eventually { await storedLimit(f, future) == nil })
    }

    @Test func shutdownCancelsTimersAndKeepsTheLimit() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))
        await f.agents.recordForTesting(.limitReached(limit), agent: session.agents[0].id, session: session.id)
        await clock.waitForSleepers(1)
        await f.agents.shutdown()
        #expect(await f.agents.limitTimerCount == 0)
        #expect(await TerminalProbe.eventually { clock.sleeperCount == 0 })
        clock.advance(by: .seconds(60))
        // Kept on disk for the next start, which clears it once the reset has passed.
        #expect(await storedLimit(f, session) == limit)
    }

    @Test func forgettingAnAgentCancelsItsTimer() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(60))), agent: agent, session: session.id)
        await clock.waitForSleepers(1)
        await f.agents.forget([agent])
        #expect(await f.agents.limitTimerCount == 0)
        // Cancelled, not just dropped: its sleep leaves the clock.
        #expect(await TerminalProbe.eventually { clock.sleeperCount == 0 })
    }

    @Test func aPastResetClearsOnlyALimitOfItsOwnKind() async throws {
        let at = ManagerFixture.now
        let weekly = AgentLimit(kind: .weekly, resetsAt: at.addingTimeInterval(600))
        let pastSession = AgentLimit(kind: .session, resetsAt: at.addingTimeInterval(-1))
        #expect(AgentSupervisor.merged(pastSession, over: weekly, at: at, accountID: nil) == weekly)
        #expect(AgentSupervisor.merged(AgentLimit(kind: .weekly, resetsAt: at), over: weekly, at: at, accountID: nil) == nil)
        #expect(AgentSupervisor.merged(pastSession, over: nil, at: at, accountID: nil) == nil)
        // A stored limit that has passed too is no reason to keep anything.
        let pastWeekly = AgentLimit(kind: .weekly, resetsAt: at.addingTimeInterval(-5))
        #expect(AgentSupervisor.merged(pastSession, over: pastWeekly, at: at, accountID: nil) == nil)

        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.recordForTesting(.limitReached(weekly), agent: agent, session: session.id)
        await f.agents.recordForTesting(.limitReached(pastSession), agent: agent, session: session.id)
        #expect(await storedLimit(f, session) == weekly)
        #expect(await f.agents.limitTimerCount == 1)
    }

    @Test func startupLeavesArchivedSessionsAlone() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let past = try await f.rootSession(named: "past")
        let future = try await f.manager.createSession(SessionCreateParams(projectID: past.projectID, name: "future", workspace: .root)).session
        let passed = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(-1))
        let ahead = AgentLimit(kind: .weekly, resetsAt: ManagerFixture.now.addingTimeInterval(90))
        try await f.store.updateSession(past.id) { $0.agents[0].limit = passed; $0.status = .archived }
        try await f.store.updateSession(future.id) { $0.agents[0].limit = ahead; $0.status = .archived }

        await f.agents.restoreLimits()
        #expect(await storedLimit(f, past) == passed)
        #expect(await storedLimit(f, future) == ahead)
        #expect(await f.agents.limitTimerCount == 0)
    }

    /// ChatGPT can reset a Codex account's usage early: a fresh read showing the limited window under full lifts the
    /// limit like the reset passing would (and calls the reset handler); Claude's limits stay with their own timer.
    @Test(.timeLimit(.minutes(1)), arguments: [(ProviderID.codex, true), (ProviderID.claude, false)])
    func usageShowingTheLimitedWindowLiftedClearsACodexLimit(provider: ProviderID, clears: Bool) async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await f.store.updateSession(session.id) {
            $0.agents[0].provider = provider
            $0.agents[0].limit = Self.sessionLimit
        }
        let resumed = Mutex<[AgentID]>([])
        await f.agents.setLimitResetHandler { agent, _ in resumed.withLock { $0.append(agent) } }
        let account = Account.usageKey(pin: session.agents[0].accountID, provider: provider)
        let full = UsageWindow(utilization: 1, resetsAt: Self.reset, durationMinutes: 300)
        let fresh = UsageWindow(utilization: 0, resetsAt: Self.reset.addingTimeInterval(18000), durationMinutes: 300)

        await f.agents.usageRecorded(account: account, usage: AccountUsage(fiveHour: full, updatedAt: ManagerFixture.now))
        #expect(await storedLimit(f, session) == Self.sessionLimit)
        // The limited window itself under full (stale or rounded) is no lift.
        let stale = UsageWindow(utilization: 0.9, resetsAt: Self.reset, durationMinutes: 300)
        await f.agents.usageRecorded(account: account, usage: AccountUsage(fiveHour: stale, updatedAt: ManagerFixture.now))
        #expect(await storedLimit(f, session) == Self.sessionLimit)
        await f.agents.usageRecorded(account: account, usage: AccountUsage(fiveHour: fresh, updatedAt: ManagerFixture.now))
        #expect(await (storedLimit(f, session) == nil) == clears)
        #expect(resumed.withLock { $0 } == (clears ? [agent] : []))
    }
}
