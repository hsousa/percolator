import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.clear` end to end: a real daemon, a real `DaemonClient` (#122).
@Suite(.timeLimit(.minutes(1))) struct ClearAgentWireTests {
    @Test(.timeLimit(.minutes(1)))
    func theClientSeesTheEventAndAnEmptyResubscribeEvenAfterARestart() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let first = try await setup.start()
        let (client, session) = try await setup.connectWithSession()
        let agent = session.agents[0].id
        try setup.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hello"))) == .accepted)
        _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }

        let cleared = try await client.clearAgent(agent: agent)
        #expect(cleared.conversationID == nil)
        #expect(cleared.previousConversationIDs.count == 1)
        let seen = await events.collect { $0 == .conversationCleared }
        #expect(seen.last == .conversationCleared)
        // The daemon ended the stream after the event: the consumer resubscribes.
        #expect(await events.next() == nil)
        let (snapshot, _) = try await client.subscribe(agent: agent)
        #expect(snapshot.conversation == Conversation())
        await client.close()
        await first.stop()

        let second = try await setup.start()
        defer { await second.stop() }
        let (again, _) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        defer { await again.close() }
        let (restored, _) = try await again.subscribe(agent: agent)
        #expect(restored.conversation == Conversation())
    }

    @Test(.timeLimit(.minutes(1)))
    func aBusyTurnIsRefusedWithTurnActiveOverTheWire() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { await client.close() }
        let agent = session.agents[0].id
        try setup.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial"), "#hang"])
        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "long"))) == .accepted)
        // `FakeLine.text` is a whole assistant line, so the turn is in flight once its `assistantBlocks` arrive.
        _ = await events.collect { if case .assistantBlocks = $0 { true } else { false } }

        let error = await #expect(throws: ProtocolError.self) { try await client.clearAgent(agent: agent) }
        #expect(error?.code == .turnActive)
        _ = try await client.request(.agentInterrupt(AgentTarget(agentID: agent)))
    }
}
