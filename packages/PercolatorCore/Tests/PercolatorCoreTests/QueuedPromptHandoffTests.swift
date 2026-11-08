import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The prompt queue through a real hand-off (#148): `openAgentInTerminal` stopping a running turn with prompts queued, and
/// `returnAgentToRendered` after it.
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptHandoffTests {
    private static func sentPrompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private func expectError(_ code: ProtocolError.Code, _ body: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        let error = await #expect(throws: ProtocolError.self, sourceLocation: sourceLocation) { try await body() }
        #expect(error?.code == code, sourceLocation: sourceLocation)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandOffPausesTheQueueAndItStaysPausedAfterReturningUntilANewSend() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let agent = idle.agent
        // A turn that runs until it is stopped.
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial", messageID: "msg_9"), "#hang"])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long task"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["hello", "long task"] })
        #expect(await f.agents.isInTurn(agent))
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "queued one"))
        #expect(await f.agents.queue(of: agent, in: idle.session).items.map(\.text) == ["queued one"])

        // The hand-off's TUI (the fake on a terminal, no scenario) runs until the agent returns.
        _ = try await handOff(f, agent, interrupt: true)
        #expect(try #require(await f.store.session(idle.session.id)).agents[0].mode == .terminal)
        // The stopped turn's settle found the conversation in a terminal: the queue waits, paused, and nothing was sent.
        #expect(await TerminalProbe.eventually { await f.agents.queue(of: agent, in: idle.session).paused })
        #expect(await f.agents.queue(of: agent, in: idle.session).items.map(\.text) == ["queued one"])
        #expect(await !f.agents.isInTurn(agent))
        let id = try #require(await f.agents.queue(of: agent, in: idle.session).items.first?.id)
        await expectError(.inTerminal) { try await f.manager.queueSendNow(QueuedPromptTarget(agentID: agent, id: id)) }
        await expectError(.inTerminal) { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "refused")) }
        #expect(Self.sentPrompts(f.fake) == ["hello", "long task"])

        // Back in the rendered view the queue stays paused: returning starts nothing.
        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: agent))
        try await Task.sleep(for: .milliseconds(200))
        let after = await f.agents.queue(of: agent, in: idle.session)
        #expect(after.items.map(\.id) == [id])
        #expect(after.paused)
        #expect(await !f.agents.isInTurn(agent))
        #expect(Self.sentPrompts(f.fake) == ["hello", "long task"])

        // A new send resumes it, the oldest first; its successful end starts the new one.
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.text("q", messageID: "msg_q"), FakeLine.result("q"),
            "#await", FakeLine.text("n", messageID: "msg_n"), FakeLine.result("n"),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "newer"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["hello", "long task", "queued one", "newer"] })
        #expect(await TerminalProbe.eventually { await f.agents.queue(of: agent, in: idle.session) == PromptQueue() })
        await f.agents.stop([agent])
    }
}
