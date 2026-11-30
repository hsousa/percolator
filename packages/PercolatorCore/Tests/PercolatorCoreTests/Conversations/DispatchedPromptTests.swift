import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// A dispatched queued prompt's conversation row and its removal from the stored queue are one transaction (#1002).
@Suite(.timeLimit(.minutes(1))) struct DispatchedPromptTests {
    private struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make(recordTurns: true, recordConversations: true)
            return Rig(f: f, session: try await f.rootSession())
        }

        /// Queues two prompts, pops the first and publishes its row, as a runner starting its turn does.
        func dispatchHead() async throws {
            await f.agents.mutateQueue(agent, in: session) { queue in
                queue.items = ["q1", "q2"].map { QueuedPrompt(id: $0, text: $0, queuedAt: ManagerFixture.now) }
            }
            _ = try #require(await f.agents.popQueueHead(agent: agent, in: session))
            f.agents.hub.publish(.userMessage(UserMessage(id: "u1", text: "q1", parentToolUseID: nil)), for: agent, queued: "q1")
            await f.agents.conversations.sync()
        }

        func rows() async -> [ConversationItem] {
            await f.agents.conversations.conversations(of: agent).flatMap(\.conversation.items)
        }
    }

    @Test func theRowAndTheRemovalCommitBeforeTheDispatchEnds() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await rig.dispatchHead()
        #expect(await rig.rows().count == 1)
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q2"])
        await rig.f.agents.finishDispatch(agent: rig.agent, in: rig.session)
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q2"])
    }

    @Test func aRemovalThatFailsRollsTheRowBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.f.agents.mutateQueue(rig.agent, in: rig.session) { queue in
            queue.items = ["q1", "q2"].map { QueuedPrompt(id: $0, text: $0, queuedAt: ManagerFixture.now) }
        }
        // The agent's one "couldn't save" notice goes first: published later, its own row would carry the prompt's.
        try rig.f.database.execute(sql: """
            CREATE TRIGGER fail_item BEFORE INSERT ON item BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END
            """)
        rig.f.agents.hub.publish(.notice(AgentNotice(level: .info, text: "first")), for: rig.agent)
        rig.f.agents.hub.publish(.turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)), for: rig.agent)
        await rig.f.agents.conversations.sync()
        await rig.f.agents.conversations.sync()
        try rig.f.database.execute(sql: "DROP TRIGGER fail_item")
        _ = try #require(await rig.f.agents.popQueueHead(agent: rig.agent, in: rig.session))
        try rig.f.database.failLogWrites("promptQueue")
        rig.f.agents.hub.publish(.userMessage(UserMessage(id: "u1", text: "q1", parentToolUseID: nil)), for: rig.agent, queued: "q1")
        await rig.f.agents.conversations.sync()
        #expect(await !rig.rows().contains { if case .user = $0 { true } else { false } })
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q1", "q2"])
    }

    @Test func aRowThatFailsKeepsThePromptStoredUntilTheDispatchEnds() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.f.database.execute(sql: """
            CREATE TRIGGER fail_item BEFORE INSERT ON item BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END
            """)
        try await rig.dispatchHead()
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q1", "q2"])
        // The turn started all the same: the prompt must not be sent again.
        await rig.f.agents.finishDispatch(agent: rig.agent, in: rig.session)
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q2"])
    }

    @Test func aStartThatFailsAfterTheRowStillPutsThePromptBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await rig.f.agents.mutateQueue(rig.agent, in: rig.session) { queue in
            queue.items = [QueuedPrompt(id: "q1", text: "q1", queuedAt: ManagerFixture.now)]
        }
        let head = try #require(await rig.f.agents.popQueueHead(agent: rig.agent, in: rig.session))
        rig.f.agents.hub.publish(.userMessage(UserMessage(id: "u1", text: "q1", parentToolUseID: nil)), for: rig.agent, queued: "q1")
        await rig.f.agents.restoreQueueHead(head, agent: rig.agent, in: rig.session)
        await rig.f.agents.conversations.sync()
        #expect(rig.f.queueLog(rig.session).read(rig.agent).items.map(\.id) == ["q1"])
    }

    /// Through the dispatcher: a queued turn leaves the queue and has its row.
    @Test func aQueuedPromptSentByTheDispatcherLeavesTheStoredQueue() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("ok"), "#hang"])
        try rig.f.queueLog(rig.session).write(
            PromptQueue(items: [QueuedPrompt(id: "q1", text: "held", queuedAt: ManagerFixture.now)]), for: rig.agent, resume: true
        )
        await rig.f.manager.startHeldQueue(rig.agent)
        #expect(try rig.f.database.queueRow(rig.agent) == nil)
        await rig.f.agents.conversations.sync()
        #expect(await rig.rows().contains { if case .user(let message) = $0 { message.text == "held" } else { false } })
        await rig.f.agents.stop([rig.agent])
    }
}
