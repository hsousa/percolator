import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The `queueOperations` paths of the prompt queue (#148): a prompt that arrives while `deliver` or Send now holds the
/// session's guard waits for it instead of being refused, and with no queue work holding it the guard still refuses.
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptOperationTests {
    private static let held = [
        "#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one"),
        "#await", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"),
        "#await", FakeLine.text("three", messageID: "msg_3"), FakeLine.result("three"),
    ]

    private func fixture() async throws -> (ManagerFixture, Session, AgentID) {
        let f = try await ManagerFixture.make(recordTurns: true)
        let session = try await f.rootSession()
        return (f, session, session.agents[0].id)
    }

    // A second prompt arriving while the first sits in `deliver`'s in-turn branch with an empty queue: only
    // `queueOperations` makes it wait (the queue is empty), so it queues behind the first instead of `sessionBusy`.
    @Test(.timeLimit(.minutes(1)))
    func aPromptWhileDeliverQueuesAnotherWaitsAndQueuesBehindIt() async throws {
        let f = try await fixture()
        let (fixture, session, agent) = f
        defer { fixture.temp.remove() }
        try fixture.fake.enqueue(Self.held)
        try await fixture.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        #expect(await TerminalProbe.eventually { !fixture.fake.userLines().isEmpty })
        let manager = fixture.manager
        let second = TaskBox()
        let once = Once()
        await manager.setAfterTurnCheckForTesting {
            guard await once.first() else { return }
            await second.start { try await manager.prompt(AgentPromptParams(agentID: agent, text: "three")) }
            _ = await TerminalProbe.eventually { await manager.operationWaiterCount(session.id) == 1 }
        }
        try await manager.prompt(AgentPromptParams(agentID: agent, text: "two"))
        await manager.setAfterTurnCheckForTesting(nil)
        try await second.value()
        #expect(await fixture.agents.queue(of: agent, in: session).items.map(\.text) == ["two", "three"])
        #expect(await fixture.agents.queue(of: agent, in: session).paused == false)
        await fixture.agents.setTurnSettledHandler(nil)
        await fixture.agents.stop([agent])
    }

    // A prompt arriving while Send now dispatches the head (the queue is empty then, the head popped): it waits for the
    // guard and queues behind the turn that just started.
    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringSendNowDispatchWaitsAndQueues() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.held)
        await f.agents.mutateQueue(agent, in: session) {
            $0 = PromptQueue(items: [QueuedPrompt(id: "q0", text: "one", queuedAt: ManagerFixture.now)], paused: true)
        }
        let manager = f.manager
        let prompt = TaskBox()
        await f.agents.setBeforeLaunchForTesting {
            await prompt.start { try await manager.prompt(AgentPromptParams(agentID: agent, text: "two")) }
            _ = await TerminalProbe.eventually { await manager.operationWaiterCount(session.id) == 1 }
        }
        try await manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: "q0"))
        await f.agents.setBeforeLaunchForTesting(nil)
        try await prompt.value()
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["two"])
        #expect(await f.agents.isInTurn(agent))
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    // Not held by queue work: another operation's guard refuses Send now, and refuses a prompt beside an empty queue.
    @Test(.timeLimit(.minutes(1)))
    func anotherOperationsGuardStillRefusesSendNow() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        await f.agents.mutateQueue(agent, in: session) {
            $0 = PromptQueue(items: [QueuedPrompt(id: "q0", text: "one", queuedAt: ManagerFixture.now)], paused: true)
        }
        try await f.manager.beginOperation(on: session.id)
        let refused = await #expect(throws: ProtocolError.self) {
            try await f.manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: "q0"))
        }
        #expect(refused?.code == .sessionBusy)
        // The refused Send now left no queue-operation mark behind: an empty-queue prompt is still refused.
        await f.agents.mutateQueue(agent, in: session) { $0 = PromptQueue() }
        let prompt = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "x"))
        }
        #expect(prompt?.code == .sessionBusy)
        await f.manager.endOperation(on: session.id)
        #expect(await f.manager.queueOperations.isEmpty)
    }

    // #1177: queue work (an idle compaction's launch) lets the guard go while a prompt finding it held decides: the prompt
    // takes the now free guard and starts, instead of answering a stale `sessionBusy`.
    @Test(.timeLimit(.minutes(1)))
    func aGuardQueueWorkLetsGoDuringTheClaimIsTaken() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("x")])
        let manager = f.manager
        try await manager.holdAsQueueWork(session.id)
        let once = Once()
        await manager.setDuringClaimForTesting {
            guard await once.first() else { return }
            await manager.releaseQueueWork(session.id)
        }
        try await manager.prompt(AgentPromptParams(agentID: agent, text: "x"))
        await manager.setDuringClaimForTesting(nil)
        #expect(await TerminalProbe.eventually { f.fake.userLines().count == 1 })
        #expect(await manager.sessionsInOperation.isEmpty)
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }
}

extension SessionManager {
    fileprivate func holdAsQueueWork(_ id: SessionID) async throws {
        try await beginOperation(on: id)
        queueOperations.insert(id)
    }

    fileprivate func releaseQueueWork(_ id: SessionID) {
        queueOperations.remove(id)
        endOperation(on: id)
    }
}

/// A task started from inside a hook, awaited later.
private actor TaskBox {
    private var task: Task<Void, any Error>?

    func start(_ body: @escaping @Sendable () async throws -> Void) { task = Task { try await body() } }

    func value() async throws {
        guard let task else {
            Issue.record("the task never started")
            return
        }
        try await task.value
    }
}

/// True for the first caller only.
private actor Once {
    private var used = false
    func first() -> Bool {
        defer { used = true }
        return !used
    }
}
