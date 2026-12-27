import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The turn that submitted its work isn't news while that is in the merge queue (#1639), as one that leaves background work
/// running (#747): the session's
/// row shows the queue, and the landing is the one notification.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueUnreadTests {
    private static let task = [FakeLine.taskStarted(id: "m1", toolUseID: "toolu_1", title: "Monitor")]
    private static let turn = ["#touch busy", "#waitfile go", FakeLine.result("submitted")]
    private static let news: Set<NotificationKind> = [.finished, .reportedDone, .reportedBlocked]

    private struct Run {
        let rig: MergeQueueRig
        let queue: MergeQueue
        let session: Session
        let agent: AgentID
        let entry: MergeQueueEntry
        let gate: Shared<Bool>
        let notifications: Shared<[HostNotification]>
        let notifier: HostNotifier

        var isUnread: Bool { get async { await rig.f.store.session(session.id)?.unread == true } }
        var kinds: [NotificationKind] { notifications.value.map(\.kind) }

        /// A turn that submits its work, and ends while that is held before its push.
        static func start(_ report: SessionOutcomeState? = nil, steered: Bool = false, withTask: Bool = false, then rest: [String] = []) async throws -> Run {
            let rig = try await MergeQueueRig.unapproved()
            let notifications = Shared<[HostNotification]>([])
            let queue = try await rig.approved()
            let session = try await rig.session("a")
            let store = rig.f.store, hub = rig.f.hub
            let notifier = HostNotifier(hub: hub, initialSessions: { (await store.snapshot.sessions, hub.lastSeq) })
            await notifier.start()
            let events = await notifier.subscribe(kinds: news, viewing: []).events
            Task { for await item in events { notifications.value.append(item) } }
            let agent = try #require(session.agents.first?.id)
            try rig.f.fake.enqueue(["#await", FakeLine.initialize()] + (withTask ? task : []) + turn + rest)
            try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "land it"))
            #expect(await rig.f.fake.reached("busy"))
            let reached = Shared(false), gate = Shared(false)
            await queue.hold(at: .beforePush, reached, gate: gate)
            let entry = try await queue.submit(
                MergeQueueSubmission(sessionID: session.id, agentID: agent, outcome: MergeQueueOutcome(state: .done, summary: "Fixed it")))
            #expect(await waitFor { reached.value })
            if let report {
                _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: session.id, state: report, summary: "so"), agent: agent)
            }
            if steered { await rig.f.agents.noteSteered(agent) }
            try rig.f.fake.touch("go")
            #expect(await waitFor { await rig.f.store.session(session.id)?.status == .idle })
            return Run(rig: rig, queue: queue, session: session, agent: agent, entry: entry, gate: gate, notifications: notifications, notifier: notifier)
        }

        func isHeld() async -> Bool { await waitFor { await queue.entry(entry.id, in: rig.project.id)?.holdsNews == true } }

        func finish() async {
            gate.value = true
            await queue.waitUntilIdle(rig.project.id)
            await notifier.stop()
            await rig.stop()
        }
    }

    @Test func theLandingIsTheOneNews() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        #expect(await !run.isUnread)
        run.gate.value = true
        #expect(await waitFor { await run.isUnread })
        #expect(await run.rig.f.store.session(run.session.id)?.outcome?.state == .done)
        #expect(await waitFor { run.kinds == [.reportedDone] })
        await run.finish()
    }

    /// Neither the process exiting nor a restart loses it.
    @Test func aRestartKeepsIt() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        await run.rig.f.agents.stop([run.agent])
        await run.queue.stop()
        #expect(await !run.isUnread)
        let next = try await run.rig.connected()
        await next.waitUntilIdle(run.rig.project.id)
        #expect(await next.state(of: run.entry) == .landed)
        #expect(await waitFor { await run.isUnread })
        await run.finish()
    }

    @Test func takingTheWorkOutLetsGo() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        #expect(try await run.queue.remove(run.entry.id, in: run.rig.project.id))
        #expect(await waitFor { await run.isUnread })
        #expect(await waitFor { run.kinds == [.finished] })
        await run.finish()
    }

    @Test func whatThePersonSawIsNoNewsWhenItLands() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        _ = try await run.rig.f.manager.markSeen(SessionSeenParams(sessionID: run.session.id))
        run.gate.value = true
        await run.queue.waitUntilIdle(run.rig.project.id)
        #expect(await !run.isUnread)
        await run.finish()
    }

    @Test func aReportThatNeedsThePersonIsNewsAtOnce() async throws {
        let run = try await Run.start(.blocked)
        #expect(await waitFor { await run.isUnread })
        #expect(await waitFor { run.kinds == [.reportedBlocked] })
        await run.finish()
    }

    /// A task of the submitting turn ends while the work waits: the agent's own turn about it is no news either.
    @Test(arguments: [WokenTurnUnreadTests.progress, WokenTurnUnreadTests.end]) func aTurnTheAgentStartsItselfKeepsIt(_ woken: [String]) async throws {
        let run = try await Run.start(withTask: true, then: ["#waitfile wake"] + woken + ["#touch woken", "#hang"])
        #expect(await run.isHeld())
        try run.rig.f.fake.touch("wake")
        #expect(await run.rig.f.fake.reached("woken"))
        #expect(await waitFor { await run.rig.f.agents.conversation(of: run.agent).items.count(where: { if case .turnResult = $0 { true } else { false } }) == 2 })
        #expect(await waitFor { await !run.rig.f.agents.isInTurn(run.agent) })
        #expect(await run.isHeld())
        #expect(await !run.isUnread)
        run.gate.value = true
        #expect(await waitFor { run.kinds == [.reportedDone] })
        await run.finish()
    }

    /// Quiet: it sets no unread of its own, so the landing doesn't leave it to that turn.
    @Test func aLandingDuringAQuietTurnIsNews() async throws {
        let run = try await Run.start(withTask: true, then: ["#waitfile wake", FakeLine.initialize(), "#touch woken", "#hang"])
        #expect(await run.isHeld())
        try run.rig.f.fake.touch("wake")
        #expect(await run.rig.f.fake.reached("woken"))
        #expect(await waitFor { await run.rig.f.agents.isInTurn(run.agent) })
        run.gate.value = true
        #expect(await waitFor { run.kinds == [.reportedDone] })
        await run.finish()
    }

    @Test func archivingTellsNothing() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        #expect(await run.queue.link.withdraw(run.session.id, run.rig.project.id))
        #expect(await run.queue.state(of: run.entry) == .removed)
        #expect(await staysFalse(for: .milliseconds(200)) { await run.isUnread })
        await run.finish()
    }

    /// Nothing lands until the person looks.
    @Test func aQueueAProblemPausedHoldsNothing() async throws {
        let run = try await Run.start()
        #expect(await run.isHeld())
        await run.queue.pause(run.rig.project.id, for: MergeQueue.Halt(reason: .remote, message: "no network"))
        let session = try #require(await run.rig.f.store.session(run.session.id))
        #expect(await !run.queue.link.news.hold(run.agent, session))
        await run.finish()
    }

    /// Its end answers what was sent into it after the submission.
    @Test func aTurnSteeredSinceIsNewsAtOnce() async throws {
        let run = try await Run.start(steered: true)
        #expect(await waitFor { await run.isUnread })
        await run.finish()
    }

    /// An answer to the person's own prompt doesn't wait for the landing.
    @Test func aLaterPromptsAnswerIsNewsAtOnce() async throws {
        let run = try await Run.start(then: ["#await", FakeLine.initialize(), FakeLine.text("Yes", messageID: "msg_2"), FakeLine.result("Yes")])
        #expect(await run.isHeld())
        try await run.rig.f.manager.prompt(AgentPromptParams(agentID: run.agent, text: "and this?"))
        #expect(await waitFor { await run.isUnread })
        #expect(await run.queue.state(of: run.entry)?.isLive == true)
        await run.finish()
    }
}
