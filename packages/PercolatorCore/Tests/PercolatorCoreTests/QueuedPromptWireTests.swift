import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.queue*` end to end: a real daemon, a real `DaemonClient` (#148).
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptWireTests {
    @Test(.timeLimit(.minutes(1)))
    func takeCancelAndSendNowMapOverTheWire() async throws {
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
        _ = await events.collect { if case .assistantBlocks = $0 { true } else { false } }

        // Two prompts during the running turn queue; the published queue names them.
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "first"))) == .accepted)
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "second"))) == .accepted)
        var queue = PromptQueue()
        _ = await events.collect { event in
            if case .queueChanged(let changed) = event { queue = changed }
            return queue.items.count == 2
        }
        let first = try #require(queue.items.first)
        let second = try #require(queue.items.last)
        #expect(queue.items.map(\.text) == ["first", "second"])

        // Take returns the text and removes the item.
        #expect(try await client.queueTake(agent: agent, id: first.id).text == "first")
        _ = await events.collect { event in
            if case .queueChanged(let changed) = event { queue = changed }
            return queue.items.count == 1
        }
        #expect(queue.items.map(\.id) == [second.id])
        // The taken item is gone: a second take, a cancel and a send-now all answer notFound.
        for call in [
            { _ = try await client.queueTake(agent: agent, id: first.id) },
            { try await client.queueCancel(agent: agent, id: first.id) },
            { try await client.queueSendNow(agent: agent, id: first.id) },
            { try await client.queueCancel(agent: agent, id: "unknown") },
            { try await client.queueSendNow(agent: agent, id: "unknown") }
        ] as [@Sendable () async throws -> Void] {
            let error = await #expect(throws: ProtocolError.self) { try await call() }
            #expect(error?.code == .notFound)
        }

        // Cancelling a present item removes it.
        try await client.queueCancel(agent: agent, id: second.id)
        _ = await events.collect { event in
            if case .queueChanged(let changed) = event { queue = changed }
            return queue.items.isEmpty
        }
        #expect(queue.items.isEmpty)
        _ = try await client.request(.agentInterrupt(AgentTarget(agentID: agent)))
    }
}
