import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A `PowerAssertion` that records what it was asked; `refuses` makes `hold` fail.
final class FakePowerAssertion: PowerAssertion {
    struct State {
        var held = false
        var holds = 0
        var releases = 0
        var reasons: [String] = []
        var refuses = false
    }

    let state = Mutex(State())

    var held: Bool { state.withLock(\.held) }
    var holds: Int { state.withLock(\.holds) }
    var releases: Int { state.withLock(\.releases) }

    func refuse(_ refuses: Bool) { state.withLock { $0.refuses = refuses } }

    func hold(reason: String) -> Bool {
        state.withLock { state in
            state.reasons.append(reason)
            guard !state.refuses else { return false }
            if !state.held { state.holds += 1 }
            state.held = true
            return true
        }
    }

    func release() {
        state.withLock { state in
            guard state.held else { return }
            state.held = false
            state.releases += 1
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct KeepAwakeTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")

    static func session(
        _ local: String, status: SessionStatus = .idle, turn: AgentTurnState? = nil, runningTasks: Int? = nil
    ) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [])
        agent.turn = turn
        agent.runningTasks = runningTasks
        return Session(
            id: SessionID(host: host, local: local), projectID: project, name: local, workspace: .root, status: status,
            agents: [agent], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    static func running(_ local: String) -> Session { session(local, status: .running, turn: .running) }

    static func settings(keepAwake: Bool?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, keepAwake: keepAwake)
    }

    final class SlotJobs: Sendable {
        let live = Mutex(false)
        let asked = Mutex(0)
    }

    struct Rig {
        let hub = EventHub()
        let assertion = FakePowerAssertion()
        let clock = ManualClock()
        let slots = SlotJobs()
        let keepAwake: KeepAwake

        init(_ sessions: [Session] = [], keepAwake setting: Bool? = nil) async {
            let hub = hub, slots = slots
            keepAwake = KeepAwake(
                hub: hub, seed: { (sessions, KeepAwakeTests.settings(keepAwake: setting), hub.lastSeq) },
                assertion: assertion, clock: clock,
                liveSlotJobs: {
                    slots.asked.withLock { $0 += 1 }
                    return slots.live.withLock { $0 }
                })
            await keepAwake.start()
            await keepAwake.settled(through: 0)
        }

        func publish(_ event: Event) async {
            let seq = hub.publish(event).seq
            await keepAwake.settled(through: seq)
        }

        func upsert(_ session: Session) async { await publish(.sessionUpserted(session)) }

        /// Moves past the release grace once the release timer sleeps.
        func passGrace() async {
            await clock.waitForSleepers()
            clock.advance(by: KeepAwake.releaseGrace)
        }
    }

    // MARK: What counts as working

    @Test func runningTurnsCreatingSessionsAndBackgroundTasksCountButWaitingOnThePersonDoesNot() {
        #expect(KeepAwake.isWorking(Self.running("a")))
        #expect(KeepAwake.isWorking(Self.session("a", status: .creating)))
        #expect(KeepAwake.isWorking(Self.session("a", status: .idle, runningTasks: 2)))
        #expect(!KeepAwake.isWorking(Self.session("a", status: .waiting, turn: .waiting)))
        #expect(!KeepAwake.isWorking(Self.session("a", status: .idle)))
        #expect(!KeepAwake.isWorking(Self.session("a", status: .idle, runningTasks: 0)))
        #expect(!KeepAwake.isWorking(Self.session("a", status: .archived, turn: .running)))
        #expect(!KeepAwake.isWorking(Self.session("a", status: .missing, runningTasks: 1)))
    }

    // MARK: Hold and release

    @Test func holdsWhileATurnRunsAndReleasesAfterTheGrace() async {
        let rig = await Rig([Self.session("a")])
        #expect(await !rig.keepAwake.isHolding)
        await rig.upsert(Self.running("a"))
        #expect(rig.assertion.held)
        #expect(rig.assertion.state.withLock(\.reasons).first == KeepAwake.reason)
        await rig.upsert(Self.session("a"))
        #expect(rig.assertion.held, "held through the grace")
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        #expect(await !rig.keepAwake.isHolding)
        #expect(rig.assertion.releases == 1)
        await rig.keepAwake.stop()
    }

    @Test func aTurnInsideTheGraceKeepsTheSameHold() async {
        let rig = await Rig([Self.running("a")])
        #expect(rig.assertion.held)
        await rig.upsert(Self.session("a"))
        await rig.clock.waitForSleepers()
        await rig.upsert(Self.running("b"))
        rig.clock.advance(by: KeepAwake.releaseGrace)
        #expect(await staysFalse(for: .milliseconds(100)) { !rig.assertion.held })
        #expect(rig.assertion.holds == 1 && rig.assertion.releases == 0)
        await rig.keepAwake.stop()
    }

    /// #1590: a merge queue at work counts like a working agent, and obeys the same setting.
    @Test func aWorkingMergeQueueHoldsUntilItStops() async {
        let rig = await Rig([Self.session("a")])
        await rig.keepAwake.setLanding(Self.project, true)
        #expect(rig.assertion.held)
        await rig.keepAwake.setLanding(Self.project, false)
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        await rig.keepAwake.stop()

        let off = await Rig(keepAwake: false)
        await off.keepAwake.setLanding(Self.project, true)
        #expect(!off.assertion.held)
        await off.keepAwake.stop()
    }

    /// #1726: nobody may be at the Mac a phone clones on.
    @Test func aRunningCloneHoldsUntilItEnds() async {
        let rig = await Rig([Self.session("a")])
        await rig.keepAwake.setCloning(true)
        #expect(rig.assertion.held)
        await rig.keepAwake.setCloning(false)
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        await rig.keepAwake.stop()
    }

    @Test func manySessionsShareOneHeldUntilTheLastStops() async {
        let rig = await Rig([Self.running("a"), Self.running("b")])
        #expect(rig.assertion.holds == 1)
        await rig.upsert(Self.session("a"))
        #expect(rig.clock.sleeperCount == 0, "b still works: no release timer")
        await rig.upsert(Self.session("b", status: .waiting, turn: .waiting))
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        #expect(rig.assertion.holds == 1)
        await rig.keepAwake.stop()
    }

    @Test func aRemovedOrArchivedSessionStopsCounting() async {
        let rig = await Rig([Self.running("a"), Self.running("b")])
        await rig.publish(.sessionRemoved(SessionRemoved(sessionID: Self.running("a").id, projectID: Self.project)))
        var archived = Self.running("b")
        archived.status = .archived
        await rig.upsert(archived)
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        await rig.keepAwake.stop()
    }

    @Test func aRemovedProjectsSessionsStopCounting() async {
        let rig = await Rig([Self.running("a")])
        await rig.publish(.projectRemoved(ProjectRemoved(projectID: Self.project)))
        await rig.passGrace()
        #expect(await waitFor { !rig.assertion.held })
        await rig.keepAwake.stop()
    }

    // MARK: The setting

    @Test func offHoldsNothingAndTurningItOffReleasesAtOnce() async {
        let off = await Rig([Self.running("a")], keepAwake: false)
        #expect(!off.assertion.held && off.assertion.holds == 0)
        await off.keepAwake.stop()

        let rig = await Rig([Self.running("a")])
        #expect(rig.assertion.held)
        await rig.publish(.hostSettingsUpdated(Self.settings(keepAwake: false)))
        #expect(!rig.assertion.held, "no grace when the person turns it off")
        await rig.publish(.hostSettingsUpdated(Self.settings(keepAwake: true)))
        #expect(rig.assertion.held, "back on mid-turn holds again")
        await rig.keepAwake.stop()
    }

    @Test func settingsWithoutTheFieldLeaveItAsItWas() async {
        let rig = await Rig([Self.running("a")])
        await rig.publish(.hostSettingsUpdated(Self.settings(keepAwake: nil)))
        #expect(rig.assertion.held)
        await rig.keepAwake.stop()
    }

    // MARK: xcslot jobs

    @Test func aLiveSlotJobExtendsTheHoldUntilItEnds() async {
        let rig = await Rig([Self.running("a")])
        rig.slots.live.withLock { $0 = true }
        await rig.upsert(Self.session("a"))
        await rig.passGrace()
        #expect(await waitFor { rig.slots.asked.withLock { $0 } == 1 })
        await rig.clock.waitForSleepers()
        #expect(rig.assertion.held, "a build is still running")
        rig.slots.live.withLock { $0 = false }
        rig.clock.advance(by: KeepAwake.slotRecheck)
        #expect(await waitFor { !rig.assertion.held })
        #expect(rig.slots.asked.withLock { $0 } == 2)
        await rig.keepAwake.stop()
    }

    @Test func slotJobsAloneNeverStartAHold() async {
        let rig = await Rig([Self.session("a")])
        rig.slots.live.withLock { $0 = true }
        await rig.upsert(Self.session("a", status: .idle))
        #expect(!rig.assertion.held)
        #expect(rig.slots.asked.withLock { $0 } == 0)
        await rig.keepAwake.stop()
    }

    // MARK: Lifecycle and failures

    /// The hub cuts off a follower that falls behind; it subscribes again and re-seeds.
    @Test func aCutOffHubStreamResubscribesAndReseeds() async {
        let hub = EventHub(), assertion = FakePowerAssertion(), source = SeedSource([])
        await source.hold()
        let keepAwake = KeepAwake(
            hub: hub,
            seed: {
                let seeded = await source.seed(hub: hub)
                return (seeded.sessions, nil, seeded.seq)
            },
            assertion: assertion, clock: ManualClock(), liveSlotJobs: { false }, hubCapacity: 1)
        await keepAwake.start()
        // Not consuming while seeding: the second event (another session, so nothing coalesces) overflows the buffer.
        hub.publish(.sessionUpserted(Self.session("b")))
        hub.publish(.sessionUpserted(Self.running("a")))
        await source.set([Self.running("a")])
        await source.release()
        #expect(await waitFor { await source.calls == 2 })
        await keepAwake.settled(through: hub.lastSeq)
        #expect(assertion.held)
        await keepAwake.stop()
    }

    @Test func stopReleasesAtOnceAndCancelsTheGrace() async {
        let rig = await Rig([Self.running("a")])
        await rig.upsert(Self.session("a"))
        await rig.clock.waitForSleepers()
        await rig.keepAwake.stop()
        #expect(!rig.assertion.held)
        #expect(await waitFor { rig.clock.sleeperCount == 0 })
        await rig.keepAwake.stop()
        #expect(rig.assertion.releases == 1)
    }

    @Test func aRestartSeedsFromSessionsAlreadyWorking() async {
        let rig = await Rig([Self.session("idle"), Self.session("busy", status: .idle, runningTasks: 1)])
        #expect(rig.assertion.held)
        await rig.keepAwake.stop()
    }

    @Test func aRefusedAssertionIsRetriedOnTheNextChange() async {
        let rig = await Rig()
        rig.assertion.refuse(true)
        await rig.upsert(Self.running("a"))
        #expect(await !rig.keepAwake.isHolding)
        rig.assertion.refuse(false)
        await rig.upsert(Self.running("b"))
        #expect(rig.assertion.held)
        #expect(await rig.keepAwake.isHolding)
        await rig.keepAwake.stop()
    }

    /// A long turn with no further changes still gets its hold once the power manager stops refusing.
    @Test func aRefusedAssertionIsRetriedOnATimerWhileWorkContinues() async {
        let rig = await Rig()
        rig.assertion.refuse(true)
        await rig.upsert(Self.running("a"))
        #expect(await !rig.keepAwake.isHolding)
        rig.assertion.refuse(false)
        await rig.clock.waitForSleepers()
        rig.clock.advance(by: KeepAwake.holdRetry)
        #expect(await waitFor { rig.assertion.held })
        await rig.keepAwake.stop()
        #expect(!rig.assertion.held)
        #expect(await waitFor { rig.clock.sleeperCount == 0 })
    }

    @Test func aPendingRetryStopsWhenTheWorkDoes() async {
        let rig = await Rig()
        rig.assertion.refuse(true)
        await rig.upsert(Self.running("a"))
        await rig.clock.waitForSleepers()
        await rig.upsert(Self.session("a"))
        #expect(await waitFor { rig.clock.sleeperCount == 0 })
        rig.assertion.refuse(false)
        #expect(await staysFalse(for: .milliseconds(100)) { rig.assertion.held })
        await rig.keepAwake.stop()
    }
}
