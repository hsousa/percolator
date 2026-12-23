import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Turns a background task wakes the idle agent for (#484), as the session and its host notifications see them: a task's
/// progress leaves the session as it was (no running state, unread kept either way, no notification); the task's end is a
/// finished turn like the person's.
@Suite(.timeLimit(.minutes(1))) struct WokenTurnUnreadTests {
    static let person = [
        FakeLine.initialize(), FakeLine.taskStarted(id: "m1", toolUseID: "toolu_1", title: "Monitor"), FakeLine.text("started"), FakeLine.result("started")
    ]
    static let progress = [FakeLine.initialize(), FakeLine.text("tick", messageID: "msg_2"), FakeLine.wokenResult("tick")]
    static let end = [
        FakeLine.taskNotification(id: "m1", toolUseID: "toolu_1", status: "completed", outputFile: nil),
        FakeLine.initialize(), FakeLine.text("done", messageID: "msg_3"), FakeLine.wokenResult("done"),
    ]

    /// The session's upserts from `iterator` until one matching `stop`.
    static func upserts(of id: SessionID, from iterator: inout AsyncStream<SequencedEvent>.Iterator, until stop: (Session) -> Bool) async -> [Session] {
        var seen: [Session] = []
        while let event = await iterator.next() {
            guard case let .sessionUpserted(session) = event.event, session.id == id else { continue }
            seen.append(session)
            if stop(session) { break }
        }
        return seen
    }

    /// What the host notifier would post for this run of upserts, starting from `baseline`.
    static func notifications(from baseline: Session, through upserts: [Session]) -> [NotificationKind] {
        var previous = baseline
        var kinds: [NotificationKind] = []
        for session in upserts {
            kinds += NotificationPolicy.notifications(from: [session.id: previous], at: ManagerFixture.now, to: [session.id: session], now: ManagerFixture.now)
                .map(\.kind)
            previous = session
        }
        return kinds
    }

    static func replied(_ text: String, agent: AgentID, in f: ManagerFixture) async -> Bool {
        await TerminalProbe.eventually {
            guard case let .turnResult(result)? = await f.agents.conversation(of: agent).items.last else { return false }
            return result.text == text
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func progressIsQuietAndTheTasksEndIsTheOneFinishedNotification() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await"] + Self.person + ["#waitfile go"] + Self.progress + Self.progress + Self.end)
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "watch it"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let seen = try await f.manager.markSeen(SessionSeenParams(sessionID: session.id))

        var after = f.hub.subscribe().makeAsyncIterator()
        try f.fake.touch("go")
        let upserts = await Self.upserts(of: session.id, from: &after) { $0.unread }
        // Running only for the end's turn: the progress turns changed nothing the person sees.
        #expect(upserts.map(\.status).filter { $0 == .running }.count == 1)
        #expect(Self.notifications(from: seen, through: upserts) == [.finished])
        #expect(await f.agents.conversation(of: agent).items.count(where: { if case .turnResult = $0 { true } else { false } }) == 4)
        await f.agents.stop([agent])
    }

    /// The person's turn that started the task holds its unread (#747); a progress turn keeps holding it (the limit still
    /// lets it go), and a prompt sent once the progress turn is over runs as usual.
    @Test(.timeLimit(.minutes(1)))
    func progressKeepsTheHeldUnread() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await"] + Self.person + ["#waitfile go"] + Self.progress + ["#await", FakeLine.text("next", messageID: "msg_4"), FakeLine.result("next")])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "watch it"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        await clock.waitForSleepers(1)
        #expect(try #require(await f.store.session(session.id)).unread == false)

        var after = f.hub.subscribe().makeAsyncIterator()
        try f.fake.touch("go")
        #expect(await Self.replied("tick", agent: agent, in: f))
        #expect(await waitFor { await !f.agents.isInTurn(agent) })
        #expect(await f.agents.heldUnreadCount == 1)
        let held = try #require(await f.store.session(session.id))
        clock.advance(by: AgentSupervisor.heldUnreadLimit)
        let released = await Self.upserts(of: session.id, from: &after) { $0.unread }
        // The progress turn showed nothing; the limit let the held unread go: one `finished`.
        #expect(released.allSatisfy { $0.status == .idle })
        #expect(Self.notifications(from: held, through: released) == [.finished])

        var next = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "next"))
        // Its end holds again: the task still runs.
        #expect(await next.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(await Self.replied("next", agent: agent, in: f))
        await f.agents.stop([agent])
    }

    /// A progress turn that asks for permission waits on the person as any turn does: what it asks is on the session.
    @Test(.timeLimit(.minutes(1)))
    func aPermissionRequestInAProgressTurnIsShownAndNotified() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await"] + Self.person + [
            "#waitfile go", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls", messageID: "msg_2"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "watch it"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let seen = try await f.manager.markSeen(SessionSeenParams(sessionID: session.id))

        var after = f.hub.subscribe().makeAsyncIterator()
        try f.fake.touch("go")
        let upserts = await Self.upserts(of: session.id, from: &after) { $0.status == .waiting }
        #expect(upserts.last?.agents[0].pendingRequest?.requestID == "r1")
        #expect(Self.notifications(from: seen, through: upserts) == [.waiting])
        await f.agents.stop([agent])
    }

    /// A prompt sent while a progress turn runs waits in the queue and goes once that turn ends.
    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringAProgressTurnIsQueuedAndSentAfterIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await"] + Self.person + [
            FakeLine.initialize(), FakeLine.text("tick", messageID: "msg_2"), "#waitfile go", FakeLine.wokenResult("tick"),
            "#await", FakeLine.text("next", messageID: "msg_4"), FakeLine.result("next"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "watch it"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await TerminalProbe.eventually { await f.agents.isInTurn(agent) })

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "next"))
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["next"])
        try f.fake.touch("go")
        #expect(await Self.replied("next", agent: agent, in: f))
        #expect(await f.agents.queue(of: agent, in: session).items.isEmpty)
        await f.agents.stop([agent])
    }
}
