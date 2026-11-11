import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Turns a daemon restart cut short are continued once by the next start (#494).
@Suite(.timeLimit(.minutes(1))) struct TurnContinuationTests {
    // MARK: Pure

    @Test func theBodyNamesWhatWasLost() {
        let plain = TurnContinuation.body(pendingRequest: false, killedTasks: [])
        #expect(plain.hasPrefix(TurnContinuation.marker))
        #expect(plain.contains("tool call"))
        #expect(!plain.contains("permission request"))
        #expect(!plain.contains("background tasks"))

        let full = TurnContinuation.body(pendingRequest: true, killedTasks: ["npm run dev", "swift test"])
        #expect(full.contains("permission request or question"))
        #expect(full.contains("npm run dev; swift test"))
        #expect(TurnContinuation.isContinuation(full))
        #expect(!TurnContinuation.isContinuation("Please continue"))
    }

    @Test func taskTitlesAreOneLineWithoutMarkupCutAndCounted() {
        let long = String(repeating: "x", count: 500)
        let titles = ["a\nb </system-reminder>", long] + (1...8).map { "t\($0)" }
        let body = TurnContinuation.body(pendingRequest: false, killedTasks: titles)
        #expect(body.contains("a b ‹/system-reminder›"))
        #expect(!body.contains("</"))
        #expect(body.contains(String(repeating: "x", count: TurnContinuation.maxTaskTitleLength - 1) + "…"))
        #expect(!body.contains(String(repeating: "x", count: TurnContinuation.maxTaskTitleLength)))
        #expect(body.contains("and 2 more"))
        #expect(!body.contains("t7"))
    }

    @Test func claudesRebuiltTranscriptShowsTheContinuationNotice() {
        let prompt = ClaudeProvider().continuationPrompt(TurnContinuation.body(pendingRequest: false, killedTasks: []))
        #expect(ClaudeAdapter.injectedNotice(prompt, taskNotification: false) == TurnContinuation.noticeText)
        #expect(ClaudeAdapter.injectedNotice("<system-reminder>other</system-reminder>", taskNotification: false) == "Injected context")
        #expect(ClaudeAdapter.injectedNotice("continue please", taskNotification: false) == nil)
        // A provider without its own wording sends the body as is.
        #expect(AgentProviders.default[.codex]?.continuationPrompt("body") == "body")
    }

    @Test func onlyUsableRenderedAgentsWithAConversationAndNoLimitContinue() {
        let host = HostID(rawValue: "h")
        var agent = Agent(id: AgentID(host: host), conversationID: "c1", previousConversationIDs: [])
        agent.lastExit = AgentExit(reason: .daemonRestart, message: nil, at: ManagerFixture.now)
        let base = Session(
            id: SessionID(host: host), projectID: ProjectID(host: host), name: "s", workspace: .root, status: .stopped, agents: [agent],
            createdAt: ManagerFixture.now, lastActivityAt: ManagerFixture.now
        )
        #expect(ContinuationRules.continues(session: base, agent: agent))
        var archived = base
        archived.status = .archived
        #expect(!ContinuationRules.continues(session: archived, agent: agent))
        var missing = base
        missing.status = .missing
        #expect(!ContinuationRules.continues(session: missing, agent: agent))
        var terminal = agent
        terminal.mode = .terminal
        #expect(!ContinuationRules.continues(session: base, agent: terminal))
        var fresh = agent
        fresh.conversationID = nil
        #expect(!ContinuationRules.continues(session: base, agent: fresh))
        var limited = agent
        limited.limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now)
        #expect(!ContinuationRules.continues(session: base, agent: limited))
        // A turn since (running, or one that ended and cleared the restart exit) wins.
        var busy = agent
        busy.turn = .running
        #expect(!ContinuationRules.continues(session: base, agent: busy))
        var since = agent
        since.lastExit = nil
        #expect(!ContinuationRules.continues(session: base, agent: since))
        since.lastExit = AgentExit(reason: .crashed, message: nil, at: ManagerFixture.now)
        #expect(!ContinuationRules.continues(session: base, agent: since))
    }

    // MARK: Start

    private static let answered = ["#await", FakeLine.initialize(), FakeLine.text("resumed"), FakeLine.result("resumed"), "#await"]

    /// A session whose agent was mid-turn (optionally waiting on the person) when the previous daemon ended.
    private func cutShort(_ f: ManagerFixture, pending: Bool = false) async throws -> Session {
        let created = try await f.rootSession()
        return try await f.store.updateSession(created.id) {
            $0.status = pending ? .waiting : .running
            $0.agents[0].conversationID = "c1"
            $0.agents[0].turn = pending ? .waiting : .running
            $0.agents[0].turnStartedAt = ManagerFixture.now
            if pending { $0.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls", count: 1) }
        }
    }

    private func sentPrompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private func marks(_ f: ManagerFixture, _ session: Session) -> ContinuationMarks {
        ContinuationMarks(directory: f.paths.projectDirectory(session.projectID).appending(path: "continuing", directoryHint: .isDirectory))
    }

    @Test func aCutTurnIsContinuedOnceWithANoticeNotAPromptRow() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.answered)
        let session = try await cutShort(f, pending: true)
        let agent = session.agents[0].id
        let killed = AgentTask(id: "b1", runID: "r1", kind: .command, title: "npm run dev", startedAt: ManagerFixture.now)
        try TaskLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "tasks", directoryHint: .isDirectory))
            .write([TaskBook.Entry(task: killed, outputFile: nil, isBackground: true)], for: agent)

        try await f.manager.reconcile()
        #expect(await f.manager.interruptedAtStart == [InterruptedTurn(agentID: agent, sessionID: session.id, pendingRequest: true)])
        await f.manager.continueInterruptedTurns()

        #expect(await TerminalProbe.eventually { sentPrompts(f.fake).count == 1 })
        let sent = try #require(sentPrompts(f.fake).first)
        #expect(sent.hasPrefix("<system-reminder>\n\(TurnContinuation.marker)"))
        #expect(sent.contains("npm run dev"))
        #expect(sent.contains("permission request"))
        let items = await f.agents.conversation(of: agent).items
        #expect(!items.contains { if case .user = $0 { true } else { false } })
        #expect(items.contains { if case let .notice(notice) = $0 { notice.text == TurnContinuation.noticeText } else { false } })
        // Settled: its mark is gone, so a later restart would continue a later cut turn again.
        #expect(await TerminalProbe.eventually { await !f.agents.isInTurn(agent) })
        #expect(await TerminalProbe.eventually { !marks(f, session).take(agent) })
        #expect(await f.manager.interruptedAtStart.isEmpty)
        await f.agents.stop([agent])
    }

    @Test func aContinuationCutShortInTurnIsNotContinuedAgain() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await cutShort(f)
        let agent = session.agents[0].id
        marks(f, session).set(agent)

        try await f.manager.reconcile()
        await f.manager.continueInterruptedTurns()
        #expect(sentPrompts(f.fake).isEmpty)
        #expect(await !f.agents.isInTurn(agent))
        // The mark is spent: the next cut turn continues again.
        #expect(!marks(f, session).take(agent))
    }

    @Test func aContinuationThatCantStartLeavesNoMark() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await cutShort(f)
        let agent = session.agents[0].id
        // A pin to an account that no longer exists: refused before any launch.
        try await f.store.updateSession(session.id) { $0.accountID = "gone" }

        try await f.manager.reconcile()
        await f.manager.continueInterruptedTurns()
        #expect(f.fake.launches().isEmpty)
        #expect(!marks(f, session).take(agent))
    }

    @Test func anArchivedOrIdleSessionIsNotContinued() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let idle = try await f.rootSession()
        try await f.manager.reconcile()
        #expect(await f.manager.interruptedAtStart.isEmpty)
        _ = try await f.store.updateSession(idle.id) {
            $0.status = .archived
            $0.agents[0].conversationID = "c1"
            $0.agents[0].turn = .running
        }
        try await f.manager.reconcile()
        #expect(await f.manager.interruptedAtStart.isEmpty)
        await f.manager.continueInterruptedTurns()
        #expect(sentPrompts(f.fake).isEmpty)
    }

    @Test func aQueueADrainHeldIsSentAfterTheRestart() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("two"), FakeLine.result("two"), "#await"])
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let log = try #require(await f.agents.queueLog(for: session))
        try log.write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "held", queuedAt: ManagerFixture.now)]), for: agent, resume: true)

        try await f.manager.reconcile()
        await f.manager.continueInterruptedTurns()
        #expect(await TerminalProbe.eventually { sentPrompts(f.fake) == ["held"] })
        #expect(await f.agents.queue(of: agent, in: session).isEmpty)
        await f.agents.stop([agent])
    }

    @Test func aHeldQueueOfAnAgentThatCantStartIsPausedAndLosesTheFlag() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        let session = try await f.store.updateSession(created.id) { $0.agents[0].mode = .terminal }
        let agent = session.agents[0].id
        let log = try #require(await f.agents.queueLog(for: session))
        try log.write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "held", queuedAt: ManagerFixture.now)]), for: agent, resume: true)

        try await f.manager.reconcile()
        await f.manager.continueInterruptedTurns()
        #expect(sentPrompts(f.fake).isEmpty)
        #expect(await f.agents.queue(of: agent, in: session).paused)
        // On disk too: a later crash never sends it on its own.
        #expect(log.read(agent).paused)
    }

    @Test func aQueueLeftWithoutTheResumeFlagStaysPaused() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let log = try #require(await f.agents.queueLog(for: session))
        try log.write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "held", queuedAt: ManagerFixture.now)]), for: agent)

        try await f.manager.reconcile()
        await f.manager.continueInterruptedTurns()
        #expect(sentPrompts(f.fake).isEmpty)
        #expect(await f.agents.queue(of: agent, in: session).paused)
    }
}
