import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.autoCompactAfter` (#905): the daemon's hard fallback for agents that never call `session_compact`: a turn that
/// ends with at least that many tokens in the context queues a compaction (a visible `/compact` turn, then the continue
/// prompt), at most once per `SessionManager.autoCompactCooldown`.
@Suite(.timeLimit(.minutes(1))) struct AutoCompactTests {
    @Test func theThresholdDefaultsToFourHundredThousandAndIsClamped() throws {
        func resolved(_ json: String?) throws -> Int {
            let agent = json.map { #"{"agent": {"autoCompactAfter": \#($0)}}"# } ?? "{}"
            return try ResolvedConfig(JSONDecoder().decode(PercolatorConfig.self, from: Data(agent.utf8))).autoCompactAfter
        }
        #expect(try resolved(nil) == 400_000)
        #expect(try resolved("300000") == 300_000)
        #expect(try resolved("50000") == ResolvedConfig.autoCompactRange.lowerBound)
        #expect(try resolved("5000000") == ResolvedConfig.autoCompactRange.upperBound)
        #expect(try resolved("0") == 0, "0 turns it off")
    }

    private struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }
    }

    private func rig(threshold: Int?) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        if let threshold {
            let json = #"""
            {"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "agent": {"autoCompactAfter": \#(threshold)},
             "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"}}
            """#
            try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        }
        return Rig(f: f, session: try await f.rootSession())
    }

    private static func turn(context: Int, reply: String = "hi") -> [String] {
        ["#await", FakeLine.initialize(), FakeLine.cachedReply(context: context, ttl: "5m"), FakeLine.result(reply)]
    }

    private static let compactTurn = [
        "#await", FakeLine.compactBoundary(uuid: "b1", pre: 150_000, post: 9_000), FakeLine.compactSummary, FakeLine.result(""),
    ]
    private static let continueTurn = ["#await", FakeLine.cachedReply(context: 10_000, ttl: "5m"), FakeLine.result("continuing")]

    private static func prompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    @Test func aTurnEndingAboveTheThresholdQueuesACompactionAndTheContinuePrompt() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.turn(context: 150_000) + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact", SessionManager.compactContinuePrompt])
    }

    @Test func aTurnBelowTheThresholdQueuesNothing() async throws {
        let rig = try await rig(threshold: nil)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.turn(context: 150_000))
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].context?.usedTokens == 150_000 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello"], "150k is under the 200k default")
    }

    @Test func zeroTurnsItOff() async throws {
        let rig = try await rig(threshold: 0)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.turn(context: 900_000))
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].context?.usedTokens == 900_000 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello"])
    }

    @Test func aCompactionThatLeavesTheContextLargeIsNotRepeatedAtOnce() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        // The compaction leaves 120k (still over): the cooldown keeps the continue turn from compacting again.
        let stubborn = ["#await", FakeLine.compactBoundary(uuid: "b1", pre: 150_000, post: 120_000), FakeLine.compactSummary, FakeLine.result("")]
        let continuing = ["#await", FakeLine.cachedReply(context: 125_000, ttl: "5m"), FakeLine.result("continuing")]
        try rig.f.fake.enqueue(Self.turn(context: 150_000) + stubborn + continuing)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact", SessionManager.compactContinuePrompt], "no second /compact")
    }
}
