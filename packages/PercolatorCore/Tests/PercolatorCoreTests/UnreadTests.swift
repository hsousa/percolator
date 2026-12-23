import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct UnreadTests {
    @Test(.timeLimit(.minutes(1)))
    func aFinishedTurnLeavesTheSessionUnreadAndMarkSeenClearsItOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        #expect(session.unread == false)
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(try #require(await f.store.session(session.id)).unread)

        let seen = try await f.manager.markSeen(SessionSeenParams(sessionID: session.id))
        #expect(seen.unread == false)
        #expect(try #require(await f.store.session(session.id)).unread == false)

        // Marking again changes nothing, so the daemon publishes nothing.
        var after = f.hub.subscribe().makeAsyncIterator()
        _ = try await f.manager.markSeen(SessionSeenParams(sessionID: session.id))
        let marker = try await f.manager.applyLayout(LayoutApplyParams(sessionID: session.id, op: .setCollapsed(.bottom, false)))
        guard case let .sessionUpserted(next)? = await after.next()?.event else {
            Issue.record("expected the layout change as the next event"); return
        }
        #expect(next == marker)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func startingAnotherTurnClearsUnread() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.text("one"), FakeLine.result("one"),
            "#await", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "first"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(try #require(await f.store.session(session.id)).unread)

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "second"))
        // Running again: unread is already false by the time the status says running.
        var sawRunningRead = false
        while let event = await events.next() {
            guard case let .sessionUpserted(updated) = event.event, updated.id == session.id else { continue }
            if updated.status == .running { sawRunningRead = !updated.unread; break }
        }
        #expect(sawRunningRead)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashDoesNotMarkTheSessionUnread() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#stderr boom", "#exit 2"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .stopped)
        #expect(try #require(await f.store.session(session.id)).unread == false)
    }

    /// An archived session has nothing left to see: archiving clears unread, and `markSeen` leaves the archived session
    /// alone (no write, no event) rather than failing, since a client's failed `markSeen` is silent anyway.
    @Test(.timeLimit(.minutes(1)))
    func archivingClearsUnreadAndMarkSeenLeavesAnArchivedSessionAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let other = try await f.manager.createSession(SessionCreateParams(projectID: session.projectID, name: "other", workspace: .root)).session
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(try #require(await f.store.session(session.id)).unread)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.unread == false)

        // An archived session that still carries the flag (state from an older daemon) isn't written to.
        let flagged = try await f.store.updateSession(session.id) { $0.agents[0].unread = true }
        var after = f.hub.subscribe().makeAsyncIterator()
        let seen = try await f.manager.markSeen(SessionSeenParams(sessionID: session.id))
        #expect(seen == flagged)
        #expect(try #require(await f.store.session(session.id)).unread)
        let marker = try await f.manager.applyLayout(LayoutApplyParams(sessionID: other.id, op: .setCollapsed(.bottom, false)))
        guard case let .sessionUpserted(next)? = await after.next()?.event else {
            Issue.record("expected the layout change as the next event"); return
        }
        #expect(next == marker)
    }

    @Test func markSeenOnAnUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.markSeen(SessionSeenParams(sessionID: SessionID(host: ManagerFixture.host, local: "nope")))
        }
        #expect(error?.code == .notFound)
    }
}
