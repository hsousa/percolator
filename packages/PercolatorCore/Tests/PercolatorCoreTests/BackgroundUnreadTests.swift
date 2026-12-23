import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A turn that ends while a background task still runs (#747) holds its `unread` back: nothing to act on yet. The news is
/// the turn the task's end wakes; without one, the hold lets go when the last task stops (after a grace for that turn), the
/// process exits, the daemon stops or `heldUnreadLimit` passes. `markSeen` and a new turn drop it.
@Suite(.timeLimit(.minutes(1))) struct BackgroundUnreadTests {
    /// The person's turn, which starts background command `b1`.
    static let person = [
        FakeLine.initialize(), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Build"), FakeLine.text("started"), FakeLine.result("started"),
    ]
    static let taskEnds = FakeLine.taskNotification(id: "b1", toolUseID: "toolu_1", status: "completed", outputFile: nil)

    struct Run {
        let f: ManagerFixture
        let clock: ManualClock
        let session: Session
        let agent: AgentID
        /// The session as the person's turn started (the notifier's baseline).
        let baseline: Session
        var events: AsyncStream<SequencedEvent>.Iterator

        /// Sends the prompt for `script` (`person` then `rest`) and waits until the person's turn is over.
        static func start(_ rest: [String], prefix: [String] = person) async throws -> Run {
            let clock = ManualClock()
            let f = try await ManagerFixture.make(agentClock: clock)
            let session = try await f.rootSession()
            let agent = session.agents[0].id
            try f.fake.enqueue(["#await"] + prefix + rest)
            var events = f.hub.subscribe().makeAsyncIterator()
            let baseline = try #require(await f.store.session(session.id))
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "build it"))
            _ = await events.statuses(of: session.id, from: .idle, until: .idle)
            return Run(f: f, clock: clock, session: session, agent: agent, baseline: baseline, events: events)
        }

        func stored() async throws -> Session { try #require(await f.store.session(session.id)) }

        /// What the notifier posts from the baseline through the session's upserts until `stop`.
        mutating func notifications(until stop: (Session) -> Bool) async -> [NotificationKind] {
            let upserts = await WokenTurnUnreadTests.upserts(of: session.id, from: &events, until: stop)
            return WokenTurnUnreadTests.notifications(from: baseline, through: upserts)
        }

        func finish() async { await f.agents.stop([agent]) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTurnEndingOnABackgroundTaskIsNotUnreadAndItsWokenNewsTurnIsTheOneFinished() async throws {
        // A task-progress turn in which the task ends: news only at its end (no `.turnStarted` clears an earlier unread).
        var run = try await Run.start(["#waitfile go", FakeLine.initialize(), Self.taskEnds, FakeLine.text("done", messageID: "msg_2"), FakeLine.wokenResult("done")])
        let f = run.f
        defer { f.temp.remove() }
        let held = try await run.stored()
        #expect(!held.unread)
        #expect(held.agents[0].runningTasks == 1)
        #expect(held.lastActivityAt == ManagerFixture.now)
        #expect(await run.f.agents.heldUnreadCount == 1)

        try run.f.fake.touch("go")
        let kinds = await run.notifications { $0.unread }
        #expect(kinds == [.finished])
        // The hold is dropped after the store publishes the turn's unread.
        #expect(await waitFor { await f.agents.heldUnreadCount == 0 })
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func theLastTaskStoppingWithoutANewsTurnSetsUnreadAfterTheGrace() async throws {
        var run = try await Run.start(["#waitfile go", Self.taskEnds, "#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        try run.f.fake.touch("go")
        #expect(await waitFor { (try? await run.stored().agents[0].runningTasks) == .some(nil) })
        // The limit's timer gave way to the grace's. The store shows the stop before the supervisor swaps them (#1138):
        // wait for the grace's timer itself, else the advance below lands while only the limit's sleeps.
        await run.clock.waitForSleeper(dueWithin: AgentSupervisor.heldUnreadGrace)
        #expect(run.clock.sleeperCount == 1)
        #expect(try await !run.stored().unread)
        run.clock.advance(by: AgentSupervisor.heldUnreadGrace)
        let kinds = await run.notifications { $0.unread }
        #expect(kinds == [.finished])
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskThatNeverEndsSetsUnreadOnceTheLimitPasses() async throws {
        var run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        run.clock.advance(by: AgentSupervisor.heldUnreadLimit - .seconds(1))
        #expect(try await !run.stored().unread)
        run.clock.advance(by: .seconds(1))
        let kinds = await run.notifications { $0.unread }
        #expect(kinds == [.finished])
        #expect(try await run.stored().agents[0].runningTasks == 1)
        await run.finish()
    }

    /// #1366: a build or test the queue still holds for the session (waiting its turn, up to an hour) is not a dev server:
    /// the limit holds on while the queue has the job, and lets go at the first limit after it is gone.
    @Test(.timeLimit(.minutes(1)))
    func aQueuedBuildHoldsPastTheLimitUntilTheQueueLetsGo() async throws {
        var run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        let queued = Mutex(true)
        let asked = Mutex<[SessionID]>([])
        await run.f.agents.setLiveSlotJob { session in
            asked.withLock { $0.append(session) }
            return queued.withLock { $0 }
        }
        await run.clock.waitForSleepers(1)
        run.clock.advance(by: AgentSupervisor.heldUnreadLimit)
        // Armed again: a fresh sleeper, nothing set.
        #expect(await waitFor { asked.withLock { $0.count } == 1 && run.clock.sleeperCount == 1 })
        #expect(asked.withLock { $0 } == [run.session.id])
        #expect(try await !run.stored().unread)
        #expect(await run.f.agents.heldUnreadCount == 1)
        queued.withLock { $0 = false }
        run.clock.advance(by: AgentSupervisor.heldUnreadLimit)
        let kinds = await run.notifications { $0.unread }
        #expect(kinds == [.finished])
        #expect(await run.f.agents.heldUnreadCount == 0)
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func theProcessExitingSetsTheHeldUnread() async throws {
        var run = try await Run.start(["#waitfile go", "#exit 0"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        try run.f.fake.touch("go")
        let kinds = await run.notifications { $0.unread }
        #expect(kinds.filter { $0 == .finished }.count == 1)
        #expect(await run.f.agents.heldUnreadCount == 0)
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func markSeenDropsTheHold() async throws {
        let run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        _ = try await run.f.manager.markSeen(SessionSeenParams(sessionID: run.session.id))
        #expect(await run.f.agents.heldUnreadCount == 0)
        #expect(await waitFor { run.clock.sleeperCount == 0 })
        run.clock.advance(by: AgentSupervisor.heldUnreadLimit)
        #expect(try await !run.stored().unread)
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewTurnDropsTheHold() async throws {
        var run = try await Run.start(["#await", FakeLine.text("next", messageID: "msg_2"), "#waitfile go", FakeLine.result("next"), "#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        try await run.f.manager.prompt(AgentPromptParams(agentID: run.agent, text: "next"))
        _ = await run.events.statuses(of: run.session.id, from: .idle, until: .running)
        #expect(await run.f.agents.heldUnreadCount == 0)
        #expect(await waitFor { run.clock.sleeperCount == 0 })
        // The next turn ends on the same running task: held again, with a fresh limit.
        try run.f.fake.touch("go")
        _ = await run.events.statuses(of: run.session.id, from: .running, until: .idle)
        await run.clock.waitForSleepers(1)
        #expect(await run.f.agents.heldUnreadCount == 1)
        #expect(try await !run.stored().unread)
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownSetsTheHeldUnread() async throws {
        let run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        await run.f.agents.shutdown()
        #expect(try await run.stored().unread)
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingDropsTheHold() async throws {
        let run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        await run.f.agents.forget([run.agent])
        #expect(await run.f.agents.heldUnreadCount == 0)
        #expect(await waitFor { run.clock.sleeperCount == 0 })
        await run.finish()
    }

    /// A session gone while its unread was held (a removed project): the limit lets go of nothing, and nothing dangles.
    @Test(.timeLimit(.minutes(1)))
    func aHoldOutlivingItsSessionEndsQuietly() async throws {
        let run = try await Run.start(["#hang"])
        let f = run.f
        defer { f.temp.remove() }
        await run.clock.waitForSleepers(1)
        try await f.store.removeSession(run.session.id)
        run.clock.advance(by: AgentSupervisor.heldUnreadLimit)
        #expect(await waitFor { await f.agents.heldUnreadCount == 0 })
        #expect(await f.store.session(run.session.id) == nil)
        await run.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aTurnEndingWithoutBackgroundTasksIsUnreadAtOnce() async throws {
        let run = try await Run.start([], prefix: [FakeLine.initialize(), FakeLine.text("hi"), FakeLine.result("hi")])
        let f = run.f
        defer { f.temp.remove() }
        #expect(try await run.stored().unread)
        #expect(await run.f.agents.heldUnreadCount == 0)
        await run.finish()
    }
}
