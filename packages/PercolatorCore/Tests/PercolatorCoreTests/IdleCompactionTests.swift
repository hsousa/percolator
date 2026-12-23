import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The daemon's idle compaction (#449) end to end with `FakeClaude`: a big turn on the 1 h cache arms it, the timer
/// (`ManualClock`) fires it, and the `/compact` turn runs silently: no prompt row, result, unread, activity, status, exit or
/// notification; a prompt sent meanwhile waits for it; the process retires after it.
@Suite(.timeLimit(.minutes(1))) struct IdleCompactionTests {
    private struct Rig {
        let f: ManagerFixture
        let clock: ManualClock
        let session: Session
        var agent: AgentID { session.agents[0].id }
    }

    private static let fireAfter: Duration = .seconds(3240)
    /// A first turn holding 250k tokens on the 1 h cache.
    private static let bigTurn = ["#await", FakeLine.initialize(), FakeLine.cachedReply(context: 250_000, ttl: "1h"), FakeLine.result("hi")]
    /// The `/compact` turn as Claude Code answers it: boundary, its summary, the result.
    private static let compactTurn = [
        "#await", FakeLine.compactBoundary(uuid: "b1", pre: 250_000, post: 12_000), FakeLine.compactSummary, FakeLine.result(""),
    ]

    private func rig(config: String? = nil) async throws -> Rig {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(recordTurns: true, agentClock: clock, recordConversations: true)
        // These turns hold 250k: the context threshold (#905) is off, so only the idle compaction is under test.
        let agent = config.map { #"{"autoCompactAfter": 0, "#  + $0.dropFirst() } ?? #"{"autoCompactAfter": 0}"#
        let json = #"""
        {"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "agent": \#(agent),
         "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"}}
        """#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        return Rig(f: f, clock: clock, session: try await f.rootSession())
    }

    /// Runs `steps`' first turn with `prompt` and waits until it is over and seen.
    private func firstTurn(_ rig: Rig, prompt: String = "hello") async throws {
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: prompt))
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].turn == nil && Self.prompts(rig.f.fake).count == 1 })
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.unread == true })
        _ = try await rig.f.manager.markSeen(SessionSeenParams(sessionID: rig.session.id))
    }

    private static func prompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private static func kinds(_ conversation: Conversation) -> [String] {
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

    @Test func aBigTurnOnTheHourCacheIsCompactedSilentlyBeforeItExpires() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn + Self.compactTurn)
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        let before = try #require(await rig.f.store.session(rig.session.id))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isProcessRunning(rig.agent) }, "the process retires after it")
        // Updates reach the store after the retirement: the gauge shows what is left.
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].context?.usedTokens == 12_000 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact"])
        #expect(Self.kinds(await rig.f.agents.conversation(of: rig.agent))
            == ["user:hello", "assistant", "result", "notice:Compacted while idle · 250k → 12k tokens"])
        let after = try #require(await rig.f.store.session(rig.session.id))
        #expect(after.unread == false)
        #expect(after.status == .idle)
        #expect(after.lastActivityAt == before.lastActivityAt)
        #expect(after.agents[0].lastExit == nil)
        #expect(after.agents[0].turn == nil)
        #expect(NotificationPolicy.notifications(from: [before.id: before], at: ManagerFixture.now, to: [after.id: after], now: ManagerFixture.now).isEmpty)
        // The store keeps what was shown live; only the person's turn has a result, with its end and TTL.
        let stored = await rig.f.agents.conversations.conversations(of: rig.agent)
        #expect(stored.map { Self.kinds($0.conversation) } == [["user:hello", "assistant", "result", "notice:Compacted while idle · 250k → 12k tokens"]])
        let last = await rig.f.agents.conversations.lastTurnResult(of: rig.agent)
        #expect(last?.cacheTTL == 3600 && last?.endedAt == ManagerFixture.now)
        #expect(await rig.f.agents.idleCompactor.armedAgents.isEmpty, "the compaction re-arms nothing")
    }

    /// #757: Claude runs a task notification it queued itself (a background command an earlier process left running) ahead
    /// of `/compact`. Its result isn't the compaction's end: the process stays until `/compact` has compacted, and the store
    /// keeps the compaction notice.
    @Test func aNotificationClaudeRunsAheadOfTheCompactionDoesNotCutItShort() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let relaunch = try ClaudeFixtures.lines("orphan-relaunch-compact").map { String(decoding: $0, as: UTF8.self) }
        try rig.f.fake.enqueue(Self.bigTurn + ["#await"] + relaunch)
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isProcessRunning(rig.agent) }, "the process retires after it")
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello", "/compact"])
        #expect(Self.kinds(await rig.f.agents.conversation(of: rig.agent))
            == ["user:hello", "assistant", "result", "notice:Compacted while idle · 30k → 8.8k tokens"], "no row for the notification's turn")
        // The store keeps what was shown: neither the notification's result nor the compaction's is a turn.
        let stored = await rig.f.agents.conversations.conversations(of: rig.agent)
        #expect(stored.map { Self.kinds($0.conversation) } == [["user:hello", "assistant", "result", "notice:Compacted while idle · 30k → 8.8k tokens"]])
    }

    @Test func aPromptSentDuringTheCompactionWaitsForIt() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let heldCompaction = ["#await", FakeLine.compactBoundary(uuid: "b1", pre: 250_000, post: 12_000), "#waitfile c1", FakeLine.result("")]
        try rig.f.fake.enqueue(Self.bigTurn + heldCompaction)
        // The compaction's process retires; the waiting prompt relaunches.
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("after", messageID: "msg_2"), FakeLine.result("after")])
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["hello", "/compact"] })
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "next"))
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).items.map(\.text) == ["next"])
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].turn == nil, "the compaction shows no turn")
        try rig.f.fake.touch("c1")
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["hello", "/compact", "next"] })
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.unread == true })
        #expect(await rig.f.agents.queue(of: rig.agent, in: rig.session).items.isEmpty)
        let kinds = Self.kinds(await rig.f.agents.conversation(of: rig.agent))
        #expect(kinds.suffix(4) == ["notice:Compacted while idle · 250k → 12k tokens", "user:next", "assistant", "result"], "\(kinds)")
        await rig.f.agents.stop([rig.agent])
    }

    @Test(arguments: [
        ["#await", FakeLine.errorResult("API Error: 500")],
        ["#await", "#exit 1"],
        // A success without a compaction boundary (#757: logged as "ended without compacting").
        ["#await", FakeLine.result("")],
    ])
    func aFailedCompactionLeavesNoTrace(_ failure: [String]) async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn + failure)
        try await firstTurn(rig)
        let before = try #require(await rig.f.store.session(rig.session.id))
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isProcessRunning(rig.agent) && Self.prompts(rig.f.fake).count == 2 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.kinds(await rig.f.agents.conversation(of: rig.agent)) == ["user:hello", "assistant", "result"])
        let after = try #require(await rig.f.store.session(rig.session.id))
        #expect(after.agents[0].lastExit == nil)
        #expect(after.status == .idle)
        #expect(after.unread == false)
        #expect(after.lastActivityAt == before.lastActivityAt)
        #expect(await rig.f.agents.conversations.conversations(of: rig.agent).map { Self.kinds($0.conversation) } == [["user:hello", "assistant", "result"]])
    }

    @Test func aPromptSentWhileTheCompactionLaunchesWaitsInsteadOfBeingRefused() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        await rig.f.agents.stop([rig.agent])
        // The compaction relaunches; the prompt queues behind it and relaunches once it retired.
        try rig.f.fake.enqueue(Self.compactTurn)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("after", messageID: "msg_2"), FakeLine.result("after")])
        let manager = rig.f.manager
        let agent = rig.agent
        let sessionID = rig.session.id
        let prompt = PromptBox()
        // Inside the compaction's launch, under the guard it holds.
        await rig.f.agents.setBeforeLaunchForTesting {
            await prompt.start { try await manager.prompt(AgentPromptParams(agentID: agent, text: "next")) }
            _ = await TerminalProbe.eventually { await manager.operationWaiterCount(sessionID) == 1 }
        }
        #expect(await rig.f.manager.idleCompact(rig.agent) == nil)
        await rig.f.agents.setBeforeLaunchForTesting(nil)
        try await prompt.value()
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["hello", "/compact", "next"] })
        await rig.f.agents.stop([rig.agent])
    }

    @Test func aCompactionStoppedMidwayLeavesNoStopRow() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn + ["#await", "#hang"])
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["hello", "/compact"] })
        #expect(await rig.f.agents.isInTurn(rig.agent))
        await rig.f.agents.stop([rig.agent])
        #expect(Self.kinds(await rig.f.agents.conversation(of: rig.agent)) == ["user:hello", "assistant", "result"])
        let after = try #require(await rig.f.store.session(rig.session.id))
        #expect(after.agents[0].lastExit == nil)
        #expect(after.status == .idle)
    }

    @Test func aPermissionRequestStopsTheCompaction() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        // A hook that asks: nobody watches the turn, so it is interrupted instead of waiting forever.
        let asking = [
            "#await", FakeLine.permission(requestID: "p1", toolUseID: "t1", command: "ls"), "#await", FakeLine.errorResult("interrupted"),
        ]
        try rig.f.fake.enqueue(Self.bigTurn + asking)
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.fireAfter)
        #expect(await TerminalProbe.eventually { rig.f.fake.stdinLines().contains { $0.contains(#""subtype":"interrupt""#) } })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isProcessRunning(rig.agent) })
        #expect(await rig.f.agents.conversation(of: rig.agent).pendingRequests.isEmpty)
        #expect(await rig.f.store.session(rig.session.id)?.status == .idle)
    }

    @Test func aCompactionThatCantLaunchLeavesNoExit() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        await rig.f.agents.stop([rig.agent])
        try ManagerFixture.writeConfig(paths: rig.f.paths, fake: rig.f.fake, claudeHome: rig.f.claudeHome, binaryPath: try rig.f.unrunnableBinary())
        #expect(await rig.f.manager.idleCompact(rig.agent) == .failed)
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].lastExit == nil)
        // An unregistered provider fails before any launch, and leaves no exit either.
        let session = try #require(await rig.f.store.session(rig.session.id))
        var unknown = session
        unknown.agents[0].provider = ProviderID("unknown")
        let project = try #require(await rig.f.store.project(session.projectID))
        await #expect(throws: ProtocolError.self) {
            try await rig.f.agents.startTurn("/compact", agent: rig.agent, in: unknown, project: project, kind: .idleCompaction)
        }
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].lastExit == nil)
    }

    @Test func aFiveMinuteCacheTurnArmsNothing() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.cachedReply(context: 250_000, ttl: "5m"), FakeLine.result("hi")])
        try await firstTurn(rig)
        #expect(await rig.f.agents.idleCompactor.armedAgents.isEmpty)
        #expect(await rig.f.agents.conversations.lastTurnResult(of: rig.agent)?.cacheTTL == 300)
        await rig.f.agents.stop([rig.agent])
    }

    @Test func aNewTurnDropsTheTimerAndItsEndArmsAgain() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let second = ["#await", "#waitfile t2", FakeLine.cachedReply(context: 150_000, ttl: "1h", messageID: "msg_2"), FakeLine.result("two")]
        try rig.f.fake.enqueue(Self.bigTurn + second)
        try await firstTurn(rig)
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents == [rig.agent] })
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "two"))
        #expect(await TerminalProbe.eventually { await rig.f.agents.idleCompactor.armedAgents.isEmpty }, "a running turn has no timer")
        try rig.f.fake.touch("t2")
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].context?.usedTokens == 150_000 })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.agents.idleCompactor.armedAgents.isEmpty, "150k is below the threshold")
        await rig.f.agents.stop([rig.agent])
    }

    @Test func turnedOffInConfigItSkips() async throws {
        let rig = try await rig(config: #"{"idleCompaction": false}"#)
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([true])
        await rig.f.manager.setOutcomeJudge(judge)
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        #expect(await rig.f.manager.idleCompact(rig.agent) == .disabled)
        #expect(Self.prompts(rig.f.fake) == ["hello"])
        #expect(judge.messages.isEmpty, "nothing to decide: no one-shot is spent")
        await rig.f.agents.stop([rig.agent])
    }

    @Test func aSessionReportedDoneSkips() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: rig.session.id, state: .done, summary: "shipped"))
        #expect(await rig.f.manager.idleCompact(rig.agent) == .finished)
        #expect(Self.prompts(rig.f.fake) == ["hello"])
        await rig.f.agents.stop([rig.agent])
    }

    /// #1014: a turn under `agent.autoCompactAfter` is never judged at its end, so the timer asks: done skips, once per
    /// final message.
    @Test func theTimerAsksTheJudgeAndAFinishedConversationSkips() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([true])
        await rig.f.manager.setOutcomeJudge(judge)
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        #expect(await rig.f.manager.idleCompact(rig.agent) == .finished)
        #expect(await rig.f.manager.idleCompact(rig.agent) == .finished)
        #expect(judge.messages == ["hi"], "the verdict holds for its message: asked once")
        #expect(Self.prompts(rig.f.fake) == ["hello"])
        #expect(await rig.f.store.session(rig.session.id)?.outcome == nil)
        await rig.f.agents.stop([rig.agent])
    }

    /// A wrong skip costs a full cache rewrite later: anything but a clear DONE compacts.
    @Test(arguments: [false, nil] as [Bool?])
    func anOpenOrUnjudgedConversationIsCompacted(_ answer: Bool?) async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        await rig.f.manager.setOutcomeJudge(FakeOutcomeJudge([answer]))
        try rig.f.fake.enqueue(Self.bigTurn + Self.compactTurn)
        try await firstTurn(rig)
        #expect(await rig.f.manager.idleCompact(rig.agent) == nil)
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["hello", "/compact"] })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        await rig.f.agents.stop([rig.agent])
    }

    /// The judge runs before the session's guard is taken: a prompt sent meanwhile starts at once, and its turn makes the
    /// verdict moot.
    @Test func aPromptSentWhileTheJudgeReadsStartsAtOnce() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let judge = FakeOutcomeJudge([true], gated: true)
        await rig.f.manager.setOutcomeJudge(judge)
        try rig.f.fake.enqueue(Self.bigTurn + ["#await", FakeLine.cachedReply("sure", context: 251_000, ttl: "1h", messageID: "msg_2"), "#touch replied", "#waitfile go", FakeLine.result("sure")])
        try await firstTurn(rig)
        let idle = Task { await rig.f.manager.idleCompact(rig.agent) }
        #expect(await TerminalProbe.eventually { judge.messages.count == 1 })
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "later"))
        #expect(await rig.f.fake.reached("replied"))
        judge.release()
        #expect(await idle.value == .inTurn)
        #expect(await !rig.f.manager.isJudgedFinished(rig.agent), "a verdict on a superseded message is dropped")
        try rig.f.fake.touch("go")
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(Self.prompts(rig.f.fake) == ["hello", "later"])
        await rig.f.agents.stop([rig.agent])
    }

    @Test func aHeldGuardOrAQueueSkipsIt() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.bigTurn)
        try await firstTurn(rig)
        try await rig.f.manager.beginOperation(on: rig.session.id)
        let held = await rig.f.manager.idleCompact(rig.agent)
        #expect(held == .busy, "\(String(describing: held))")
        await rig.f.manager.endOperation(on: rig.session.id)
        // Queued paused: the first turn's settle runs on its own task and may land only now (under load it did, #502); a
        // running queue would send "later" then.
        _ = await rig.f.agents.mutateQueue(rig.agent, in: rig.session) { queue in
            queue.items.append(QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now, attachments: nil))
            queue.paused = true
        }
        await rig.f.manager.turnSettled(rig.agent, session: rig.session.id, succeeded: true)
        let queued = await rig.f.manager.idleCompact(rig.agent)
        #expect(queued == .queued, "\(String(describing: queued))")
        #expect(Self.prompts(rig.f.fake) == ["hello"])
        await rig.f.agents.stop([rig.agent])
    }

    @Test func aGoneAgentSkips() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        #expect(await rig.f.manager.idleCompact(AgentID(host: ManagerFixture.host, local: "nobody")) == .gone)
    }

    @Test func onlyClaudeCompactsWhileIdle() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        var agent = rig.session.agents[0]
        #expect(await rig.f.agents.hasIdleCompaction(agent))
        agent.provider = .codex
        #expect(await rig.f.agents.hasIdleCompaction(agent) == false)
        agent.provider = ProviderID("unknown")
        #expect(await rig.f.agents.hasIdleCompaction(agent) == false)
        // Asked anyway: refused, nothing sent.
        var codex = rig.session
        codex.agents[0].provider = .codex
        let project = try #require(await rig.f.store.project(rig.session.projectID))
        let refused = await #expect(throws: ProtocolError.self) {
            try await rig.f.agents.startIdleCompaction(agent: rig.agent, in: codex, project: project)
        }
        #expect(refused?.code == .invalidRequest)
        #expect(Self.prompts(rig.f.fake).isEmpty)
    }

    // MARK: Restart

    /// Stores `context` on the agent and publishes `results` (stored as its conversation's newest), then restores.
    private func restore(_ rig: Rig, context: Int?, results: [TurnResult] = []) async throws -> Set<AgentID> {
        try await rig.f.store.updateSession(rig.session.id) { $0.agents[0].context = context.map { ContextUsage(usedTokens: $0) } }
        for result in results {
            rig.f.agents.hub.publish(.userMessage(UserMessage(id: UUID().uuidString, text: "hi", parentToolUseID: nil)), for: rig.agent)
            rig.f.agents.hub.publish(.turnCompleted(result), for: rig.agent)
        }
        await rig.f.agents.restoreIdleCompactions()
        let armed = await rig.f.agents.idleCompactor.armedAgents
        await rig.f.agents.idleCompactor.cancelAll()
        return armed
    }

    private static func result(endedAt: Date?, cacheTTL: Int?) -> TurnResult {
        TurnResult(isError: false, subtype: "success", text: "hi", durationMs: 1, costUSD: nil, endedAt: endedAt, cacheTTL: cacheTTL)
    }

    @Test func aRestartArmsAgainOnlyWhileTheFireTimeIsAhead() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let now = ManagerFixture.now
        let agent = rig.agent
        #expect(try await restore(rig, context: 250_000).isEmpty, "nothing stored")
        // Ended 10 minutes ago on the hour cache with 250k: 44 minutes left.
        #expect(try await restore(rig, context: 250_000, results: [Self.result(endedAt: now - 600, cacheTTL: 3600)]) == [agent])
        // Too little context (an idle compaction leaves little), no context: nothing.
        #expect(try await restore(rig, context: 150_000).isEmpty)
        #expect(try await restore(rig, context: nil).isEmpty)
        // The newest result decides: no TTL, a 5 min one, a past fire time, no end time (a result from before #869).
        #expect(try await restore(rig, context: 250_000, results: [Self.result(endedAt: now - 60, cacheTTL: nil)]).isEmpty)
        #expect(try await restore(rig, context: 250_000, results: [Self.result(endedAt: now - 60, cacheTTL: 300)]).isEmpty)
        #expect(try await restore(rig, context: 250_000, results: [Self.result(endedAt: now - 3300, cacheTTL: 3600)]).isEmpty)
        #expect(try await restore(rig, context: 250_000, results: [Self.result(endedAt: nil, cacheTTL: 3600)]).isEmpty)
    }

    @Test func aRestartArmsNothingForAnArchivedSession() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await rig.f.store.updateSession(rig.session.id) { $0.status = .archived }
        let result = Self.result(endedAt: ManagerFixture.now - 600, cacheTTL: 3600)
        #expect(try await restore(rig, context: 250_000, results: [result]).isEmpty)
    }
}

/// `IdleCompactionRules` (pure): what skips a compaction once its timer fired.
@Suite(.timeLimit(.minutes(1))) struct IdleCompactionRulesTests {
    private static let now = Date(timeIntervalSince1970: 1_792_000_000)
    private static let host = HostID(rawValue: "h")

    private static func session(_ agent: Agent, status: SessionStatus = .idle) -> Session {
        Session(
            id: SessionID(host: host), projectID: ProjectID(host: host), name: "s", workspace: .root, status: status, agents: [agent],
            createdAt: now, lastActivityAt: now
        )
    }

    private static let agent = Agent(id: AgentID(host: host), conversationID: "c", previousConversationIDs: [])

    private func skip(
        _ agent: Agent = agent, status: SessionStatus = .idle, outcome: SessionOutcomeState? = nil, enabled: Bool = true,
        usage: AccountUsage? = nil
    ) -> IdleCompactionSkip? {
        var agent = agent
        agent.outcome = outcome.map { SessionOutcome(state: $0, summary: "s", at: Self.now) }
        let session = Self.session(agent, status: status)
        return IdleCompactionRules.skip(session: session, agent: agent, enabled: enabled, usage: usage, now: Self.now)
    }

    /// #1014: a finished session's conversation is not continued; blocked or failed ones likely are.
    @Test func aSessionReportedDoneIsNotCompactedButBlockedOrFailedIs() {
        #expect(skip(outcome: .done) == .finished)
        #expect(skip(outcome: .blocked) == nil)
        #expect(skip(outcome: .failed) == nil)
    }

    private static func usage(fiveHour: Double? = nil, sevenDay: Double? = nil, resetsAt: Date? = nil) -> AccountUsage {
        AccountUsage(
            fiveHour: fiveHour.map { UsageWindow(utilization: $0, resetsAt: resetsAt) }, sevenDay: sevenDay.map { UsageWindow(utilization: $0, resetsAt: resetsAt) },
            updatedAt: now
        )
    }

    @Test func anIdleAgentWithAConversationIsCompacted() {
        #expect(skip() == nil)
        #expect(skip(usage: Self.usage(fiveHour: 0.89, sevenDay: 0.5)) == nil)
    }

    @Test func everyReasonSkips() {
        var agent = Self.agent
        #expect(skip(enabled: false) == .disabled)
        #expect(skip(status: .archived) == .unavailable)
        #expect(skip(status: .missing) == .unavailable)
        agent.turn = .running
        #expect(skip(agent) == .inTurn)
        agent = Self.agent
        agent.conversationID = nil
        #expect(skip(agent) == .noConversation)
        agent = Self.agent
        agent.limit = AgentLimit(kind: .session, resetsAt: Self.now + 60)
        #expect(skip(agent) == .nearUsageLimit)
    }

    @Test func aWindowAtNinetyPercentSkipsUntilItResets() {
        #expect(skip(usage: Self.usage(fiveHour: 0.9)) == .nearUsageLimit)
        #expect(skip(usage: Self.usage(sevenDay: 0.95)) == .nearUsageLimit)
        #expect(skip(usage: Self.usage(fiveHour: 0.95, resetsAt: Self.now + 60)) == .nearUsageLimit)
        #expect(skip(usage: Self.usage(fiveHour: 0.95, resetsAt: Self.now - 60)) == nil, "a window that reset says nothing")
    }
}
