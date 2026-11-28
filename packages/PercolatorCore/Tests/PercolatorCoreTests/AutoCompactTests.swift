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

    /// A large turn that reports `state` midway (#1014): the fake holds the turn open at `reported` until the test sent it.
    private static func reportingTurn(context: Int) -> [String] {
        ["#await", FakeLine.initialize(), FakeLine.cachedReply(context: context, ttl: "5m"), "#touch midturn", "#waitfile go",
         FakeLine.result("all done")]
    }

    private func runReportingTurn(_ rig: Rig, state: SessionOutcomeState) async throws {
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await rig.f.fake.reached("midturn"))
        _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: rig.session.id, state: state, summary: "finished"))
        try rig.f.fake.touch("go")
    }

    @Test func aTurnThatReportedDoneIsNotCompacted() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.reportingTurn(context: 150_000) + Self.compactTurn + Self.continueTurn)
        try await runReportingTurn(rig, state: .done)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.unread == true })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).isEmpty)
        #expect(Self.prompts(rig.f.fake) == ["hello"], "nobody continues a finished conversation")
    }

    @Test(arguments: [SessionOutcomeState.blocked, .failed])
    func aTurnThatReportedBlockedOrFailedIsStillCompacted(_ state: SessionOutcomeState) async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.reportingTurn(context: 150_000) + Self.compactTurn + Self.continueTurn)
        try await runReportingTurn(rig, state: state)
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact", SessionManager.compactContinuePrompt])
    }

    @Test func aNewTurnAfterADoneReportCompactsAtItsEnd() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        let second = ["#await", FakeLine.cachedReply(context: 160_000, ttl: "5m"), FakeLine.result("more")]
        try rig.f.fake.enqueue(Self.reportingTurn(context: 150_000) + second + Self.compactTurn + Self.continueTurn)
        try await runReportingTurn(rig, state: .done)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.unread == true })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "one more thing"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 4 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "one more thing", "/compact", SessionManager.compactContinuePrompt])
    }

    @Test func aTurnTheJudgeReadsAsFinishedIsNotCompactedNorIdleCompacted() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([true])
        await rig.f.manager.setOutcomeJudge(judge)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.cachedReply("Merged and closed.", context: 150_000, ttl: "1h"),
                                FakeLine.result("Merged and closed.")] + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { judge.messages == ["Merged and closed."] })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.manager.idleCompact(rig.agent) == .finished, "the same conversation, still finished")
        #expect(Self.prompts(rig.f.fake) == ["hello"])
        #expect(await rig.f.store.session(rig.session.id)?.outcome == nil, "a guess is never stored as the agent's claim")
    }

    @Test func aConversationWithoutAReplyHasNoFinalMessageToJudge() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        #expect(await rig.f.manager.finalMessage(of: rig.agent)?.id == nil)
    }

    @Test(arguments: [false, nil] as [Bool?])
    func aTurnTheJudgeReadsAsOpenOrCantJudgeIsCompacted(_ answer: Bool?) async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        await rig.f.manager.setOutcomeJudge(FakeOutcomeJudge([answer]))
        try rig.f.fake.enqueue(Self.turn(context: 150_000) + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 3 })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact", SessionManager.compactContinuePrompt])
    }

    @Test func aReportedDoneTurnNeedsNoJudge() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([false])
        await rig.f.manager.setOutcomeJudge(judge)
        try rig.f.fake.enqueue(Self.reportingTurn(context: 150_000))
        try await runReportingTurn(rig, state: .done)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.unread == true })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(judge.messages.isEmpty)
        #expect(Self.prompts(rig.f.fake) == ["hello"])
    }

    @Test func aNewTurnAfterAJudgedFinishedOneIsJudgedAgain() async throws {
        let rig = try await rig(threshold: 100_000)
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([true, false])
        await rig.f.manager.setOutcomeJudge(judge)
        let second = ["#await", FakeLine.cachedReply("Which one?", context: 160_000, ttl: "5m", messageID: "msg_2"), FakeLine.result("Which one?")]
        try rig.f.fake.enqueue(Self.turn(context: 150_000, reply: "Shipped.") + second + Self.compactTurn + Self.continueTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "hello"))
        #expect(await TerminalProbe.eventually { judge.messages.count == 1 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "one more thing"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 4 })
        #expect(judge.messages == ["hi", "Which one?"])
        #expect(Self.prompts(rig.f.fake) == ["hello", "one more thing", "/compact", SessionManager.compactContinuePrompt])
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

/// An outcome judge (#1014) answering from a script, one answer per call (the last repeats), recording what it read.
/// `gated`: each call waits for `release()` after recording, so a test can act while the judge is out.
final class FakeOutcomeJudge: TurnOutcomeJudging, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Bool?]
    private var read: [String] = []
    private let gate: AsyncStream<Void>?
    private let opener: AsyncStream<Void>.Continuation?

    init(_ answers: [Bool?], gated: Bool = false) {
        self.answers = answers
        if gated {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            gate = stream
            opener = continuation
        } else {
            gate = nil
            opener = nil
        }
    }

    var messages: [String] { lock.withLock { read } }
    func release() { opener?.yield() }

    func isFinished(finalMessage: String, provider: ProviderID, account: AccountID?) async -> Bool? {
        let answer = lock.withLock {
            read.append(finalMessage)
            return answers.count > 1 ? answers.removeFirst() : answers.first ?? nil
        }
        if let gate {
            for await _ in gate { break }
        }
        return answer
    }
}
