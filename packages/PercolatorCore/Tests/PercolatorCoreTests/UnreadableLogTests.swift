import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// A log row that couldn't be read is never replaced, and what it references is kept (#1002).
@Suite(.timeLimit(.minutes(1))) struct UnreadableLogTests {
    private static let agent = AgentID(host: LogDatabase.host, local: "a1")
    private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func aQueueThatCouldNotBeReadIsNotReplaced() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.queueLog(session).write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "kept", queuedAt: ManagerFixture.now)]), for: agent)
        let stored = try #require(try f.database.queueRow(agent))
        try f.database.execute(sql: "ALTER TABLE promptQueue RENAME TO hidden")
        _ = await f.agents.queue(of: agent, in: session)
        try f.database.execute(sql: "ALTER TABLE hidden RENAME TO promptQueue")
        await f.agents.mutateQueue(agent, in: session) { queue in
            queue.items.append(QueuedPrompt(id: "q2", text: "new", queuedAt: ManagerFixture.now))
        }
        #expect(try f.database.queueRow(agent) == stored)
    }

    @Test func tasksThatCouldNotBeReadAreNotReplaced() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let started = TaskSignal(kind: .started, taskID: "b1", runID: "r1", title: "Old", taskType: "local_bash")
        _ = TaskBook(agent: Self.agent, log: rows.tasks, now: Self.t0).apply(started, at: Self.t0)
        let stored = try #require(try rows.database.taskRow(Self.agent))
        try rows.database.execute(sql: "ALTER TABLE taskLog RENAME TO hidden")
        let book = TaskBook(agent: Self.agent, log: rows.tasks, now: Self.t0)
        try rows.database.execute(sql: "ALTER TABLE hidden RENAME TO taskLog")
        _ = book.apply(TaskSignal(kind: .started, taskID: "b2", runID: "r2", title: "New", taskType: "local_bash"), at: Self.t0)
        #expect(try rows.database.taskRow(Self.agent) == stored)
        // Clearing the conversation still removes it.
        book.clear()
        #expect(try rows.database.taskRow(Self.agent) == nil)
    }

    @Test func aRowWithoutAReadableQueueReferencesAnUnknownSet() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, "not json")
        #expect(throws: (any Error).self) { try PromptQueueLog.attachments(queuedFor: Self.agent, in: rows.database) }
    }

    /// Stored again at once: a daemon stopping before the conversation store catches up keeps it.
    @Test func aPromptPutBackIsStoredBeforeTheConversationStoreCatchesUp() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { queue in
            queue.items = [QueuedPrompt(id: "q1", text: "q1", queuedAt: ManagerFixture.now)]
        }
        let head = try #require(await f.agents.popQueueHead(agent: agent, in: session))
        f.agents.hub.publish(.userMessage(UserMessage(id: "u1", text: "q1", parentToolUseID: nil)), for: agent, queued: "q1")
        await f.agents.conversations.sync()
        #expect(try f.database.queueRow(agent) == nil)
        let gate = DispatchSemaphore(value: 0)
        f.agents.conversations.recorder.enqueue(.barrier { _ = gate.wait(timeout: .now() + 30) })
        let restore = Task { await f.agents.restoreQueueHead(head, agent: agent, in: session) }
        // Returns as soon as the row is there; the window only bounds a failure (the gate holds far longer).
        let missing = await staysFalse(for: .seconds(5)) { (try? f.database.queueRow(agent)) != nil }
        gate.signal()
        await restore.value
        #expect(!missing)
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q1"])
    }
}
