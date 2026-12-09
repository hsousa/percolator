import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.compact` (#905) end to end with `FakeClaude`: the compaction is a visible `/compact <focus>` turn queued behind
/// the running one; with `next` (#1333) a follow-up prompt carries the agent on, without it the agent goes idle; neither
/// prompt is a user row, and the compaction notice says the agent asked. A small context or an already queued compaction
/// queues nothing.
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

    private static func rows(_ conversation: Conversation) -> [String] {
        conversation.items.map { item in
            switch item {
            case let .user(message): "user:\(message.text)"
            case .assistant: "assistant"
            case let .notice(notice): "notice:\(notice.text)"
            case .turnResult: "result"
            case .processExit: "exit"
            default: "other"
            }
        }
    }

    private static func prompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    @Test func anIdleAgentCompactsWithItsFocusThenGoesOnWithItsNext() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.firstTurn + Self.compactTurn + Self.continueTurn)
        try await settledFirstTurn(rig)
        let result = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, focus: "keep the plan", next: "run the tests"))
        #expect(result == AgentCompactResult(queued: true, contextTokens: 90_000))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact keep the plan", SessionManager.compactFollowUpPrompt(next: "run the tests")])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).isEmpty)
        // One row for the whole compaction: neither prompt is a user row, the notice says the agent asked and what comes next.
        let rows = Self.rows(await rig.f.agents.conversation(of: rig.agent))
        #expect(!rows.contains { $0.hasPrefix("user:") && $0 != "user:hello" }, "\(rows)")
        #expect(rows.contains("notice:Conversation compacted by agent · 90k → 9k tokens · Next: run the tests"), "\(rows)")
    }

    @Test func withoutNextNothingFollowsAndTheAgentIsIdle() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.firstTurn + Self.compactTurn)
        try await settledFirstTurn(rig)
        let result = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, focus: "keep the plan"))
        #expect(result == AgentCompactResult(queued: true, contextTokens: 90_000))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 2 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact keep the plan"])
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).isEmpty)
        let rows = Self.rows(await rig.f.agents.conversation(of: rig.agent))
        #expect(rows.contains("notice:Conversation compacted by agent · 90k → 9k tokens"), "\(rows)")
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
        #expect(queue.items.map(\.text) == ["/compact"])
        #expect(queue.items.map(\.origin) == [.agentCompaction])
    }

    @Test func theFollowUpIsQueuedBehindTheCompactionWithItsOrigin() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.cachedReply(context: 90_000, ttl: "5m"), FakeLine.result("hi")]
            + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.agents.isInTurn(rig.agent) })
        _ = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, next: "run the tests"))
        let queue = await rig.f.agents.queue(of: rig.agent, in: rig.session)
        #expect(queue.items.map(\.origin) == [.agentCompaction, .agentFollowUp])
        #expect(queue.items.map(\.next) == ["run the tests", nil])
        #expect(queue.items.last?.text == SessionManager.compactFollowUpPrompt(next: "run the tests"))
    }

    @Test func cancellingTheCompactionAlsoDropsItsFollowUp() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.cachedReply(context: 90_000, ttl: "5m"), FakeLine.result("hi")])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.agents.isInTurn(rig.agent) })
        _ = try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, next: "run the tests"))
        let queue = await rig.f.agents.queue(of: rig.agent, in: rig.session)
        try await rig.f.manager.queueCancel(QueuedPromptTarget(agentID: rig.agent, id: try #require(queue.items.first).id))
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).isEmpty, "a follow-up without its compaction would lie")
    }

    @Test func onlyTheBoundaryNoticeIsAnnotated() {
        #expect(AgentCompactionAnnotation.isCompactionNotice("Conversation compacted · 90k → 9k tokens"))
        #expect(!AgentCompactionAnnotation.isCompactionNotice("Something else happened"))
        let annotation = AgentCompactionAnnotation(next: "  run\nthe tests ")
        #expect(annotation.annotated("Conversation compacted · 1k → 1k tokens") == "Conversation compacted by agent · 1k → 1k tokens · Next: run the tests")
        let long = AgentCompactionAnnotation(next: String(repeating: "x", count: 500)).annotated("Conversation compacted")
        #expect(long.hasSuffix("…") && long.count < 300)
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
            try await rig.f.manager.compactAgent(AgentCompactParams(agentID: rig.agent, next: String(repeating: "x", count: AgentCompactParams.maxNextLength + 1)))
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.compactAgent(AgentCompactParams(agentID: AgentID(host: rig.agent.host, local: "nobody")))
        }
    }
}
