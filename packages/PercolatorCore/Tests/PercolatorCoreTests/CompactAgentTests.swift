import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.compact` (#905) end to end with `FakeClaude`: the compaction is a visible `/compact <focus>` turn queued behind
/// the running one, followed by the continue prompt; a small context or an already queued compaction queues nothing.
@Suite(.timeLimit(.minutes(1))) struct CompactAgentTests {
    private struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }
    }

    private static let firstTurn = ["#await", FakeLine.initialize(), FakeLine.cachedReply(context: 90_000, ttl: "5m"), FakeLine.result("hi")]
    private static let compactTurn = [
        "#await", FakeLine.compactBoundary(uuid: "b1", pre: 90_000, post: 9_000), FakeLine.compactSummary, FakeLine.result(""),
    ]
    private static let continueTurn = ["#await", FakeLine.cachedReply(context: 10_000, ttl: "5m"), FakeLine.result("continuing")]

    private func rig() async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        return Rig(f: f, session: try await f.rootSession())
    }

    private func settledFirstTurn(_ rig: Rig) async throws {
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].turn == nil && Self.prompts(rig.f.fake).count == 1 })
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].context?.usedTokens == 90_000 })
    }

    private static func prompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    @Test func anIdleAgentCompactsWithItsFocusThenContinues() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.firstTurn + Self.compactTurn + Self.continueTurn)
        try await settledFirstTurn(rig)
        let result = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, focus: "keep the plan"))
        #expect(result == AgentCompactResult(queued: true, contextTokens: 90_000))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact keep the plan", SessionManager.compactContinuePrompt])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).isEmpty)
    }

    @Test func aSmallContextQueuesNothing() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.firstTurn)
        try await settledFirstTurn(rig)
        let result = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, minTokens: 100_000))
        #expect(result == AgentCompactResult(queued: false, contextTokens: 90_000, skipped: .small))
        #expect(Self.prompts(rig.f.fake) == ["hello"])
    }

    @Test func aCompactionAlreadyQueuedIsNotQueuedTwice() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        // The first turn stays open: both compaction prompts arrive while it runs.
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.cachedReply(context: 90_000, ttl: "5m"), FakeLine.result("hi")]
            + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.agents.isInTurn(rig.agent) })
        let first = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent))
        let second = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, focus: "other"))
        #expect(first.queued)
        #expect(second == AgentCompactResult(queued: false, contextTokens: first.contextTokens, skipped: .alreadyQueued))
        let queue = await rig.f.agents.queue(of: rig.agent, in: rig.session)
        #expect(queue.items.map(\.text) == ["/compact", SessionManager.compactContinuePrompt])
    }

    @Test func invalidParametersAndUnknownAgentsAreRefused() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, focus: String(repeating: "x", count: AgentCompactParams.maxFocusLength + 1)))
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, minTokens: -1))
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.compactAgent(AgentCompactParams(agentID: AgentID(host: rig.agent.host, local: "nobody")))
        }
    }
}
