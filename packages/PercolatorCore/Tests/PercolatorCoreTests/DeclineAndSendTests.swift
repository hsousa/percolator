import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.prompt` with `declining` (#930): while that request is pending, the turn is interrupted, every pending request
/// denied and the typed message sent as the next turn.
@Suite(.timeLimit(.minutes(1))) struct DeclineAndSendTests {
    private static let question =
        #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which?","header":"Pick","options":[{"label":"A","description":"a"}],"multiSelect":false}]},"tool_use_id":"t1"}}"#
    private static let approval = FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls")

    /// A turn that asks `requests`, reads the interrupt and one answer each, ends as interrupted, then answers two more prompts.
    private static func asking(_ requests: [String]) -> [String] {
        ["#await", FakeLine.initialize()] + requests + ["#await"] + requests.map { _ in "#await" } + [
            FakeLine.errorResult("interrupted"),
            "#await", FakeLine.text("two", messageID: "msg_2"), "#waitfile r2", FakeLine.result("two"),
            "#await", FakeLine.text("three", messageID: "msg_3"), FakeLine.result("three"),
        ]
    }

    private static func sentPrompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private static func denied(_ fake: FakeClaude) -> [String] {
        fake.stdinLines().filter { $0.contains(#""behavior":"deny""#) }
    }

    private static func interrupts(_ fake: FakeClaude) -> Int {
        fake.stdinLines().count { $0.contains(#""subtype":"interrupt""#) }
    }

    private func fixture(_ requests: [String]) async throws -> (ManagerFixture, Session, AgentID) {
        let f = try await ManagerFixture.make(recordTurns: true)
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(Self.asking(requests))
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        let count = requests.count
        let agents = f.agents
        #expect(await TerminalProbe.eventually { await agents.conversation(of: agent).pendingRequests.count == count })
        return (f, session, agent)
    }

    private func finish(_ f: ManagerFixture, _ agent: AgentID) async {
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func decliningARequestSendsTheMessageAsTheNextTurn(asksQuestion: Bool) async throws {
        let (f, session, agent) = try await fixture([asksQuestion ? Self.question : Self.approval])
        defer { f.temp.remove() }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r1"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "instead"] })
        #expect(Self.interrupts(f.fake) == 1)
        #expect(Self.denied(f.fake).count == 1)
        #expect(await f.agents.conversation(of: agent).pendingRequests.isEmpty)
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue())
        await finish(f, agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func everyPendingRequestIsDeniedAndEarlierQueuedMessagesFollow() async throws {
        let second = FakeLine.permission(requestID: "r2", toolUseID: "t2", command: "pwd")
        let (f, session, agent) = try await fixture([Self.approval, second])
        defer { f.temp.remove() }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "earlier"))
        // Naming a request that isn't the oldest counts as well.
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r2"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "instead"] })
        #expect(Self.denied(f.fake).count == 2)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["earlier"])
        #expect(await f.agents.queue(of: agent, in: session).paused == false)
        try f.fake.touch("r2")
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "instead", "earlier"] })
        await finish(f, agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleRequestIDQueuesAsAPlainPrompt() async throws {
        let (f, session, agent) = try await fixture([Self.approval])
        defer { f.temp.remove() }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "earlier"))
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "later", declining: "gone"))
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["earlier", "later"])
        #expect(await f.agents.conversation(of: agent).pendingRequests.map(\.id) == ["r1"])
        #expect(Self.interrupts(f.fake) == 0)
        #expect(await f.manager.sendNowArmed.isEmpty)
        await finish(f, agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFullQueueRefusesAndDeclinesNothing() async throws {
        let (f, session, agent) = try await fixture([Self.approval])
        defer { f.temp.remove() }
        for index in 0..<PromptQueue.maxItems {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "q\(index)"))
        }
        let refused = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r1"))
        }
        #expect(refused?.code == .invalidRequest)
        #expect(await f.agents.conversation(of: agent).pendingRequests.map(\.id) == ["r1"])
        #expect(Self.interrupts(f.fake) == 0)
        #expect(await f.agents.queue(of: agent, in: session).items.first?.text == "q0")
        await finish(f, agent)
    }

    /// Draining (#494): the request is still declined, so the turn ends; the message waits, first, for the next daemon.
    @Test(.timeLimit(.minutes(1)))
    func aDrainingDaemonDeclinesAndHoldsTheMessageFirst() async throws {
        let (f, session, agent) = try await fixture([Self.approval])
        defer { f.temp.remove() }
        let settles = SettleCounter()
        await settles.install(on: f)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "earlier"))
        await f.manager.setDraining(true)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r1"))
        #expect(await TerminalProbe.eventually { await settles.count >= 1 })
        #expect(Self.denied(f.fake).count == 1)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["instead", "earlier"])
        #expect(await f.agents.queue(of: agent, in: session).paused == false)
        #expect(Self.sentPrompts(f.fake) == ["one"])
        await finish(f, agent)
    }

    /// A request can wait with no turn running (asked after the turn's result): it is denied and the message starts the
    /// next turn, ahead of anything queued paused.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aRequestWaitingWithNoTurnRunningIsDeniedToo(queued: Bool) async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.result("one"), Self.approval, "#await",
            "#await", FakeLine.text("two", messageID: "msg_2"), "#waitfile r2", FakeLine.result("two"),
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        let agents = f.agents
        #expect(await TerminalProbe.eventually {
            let running = await agents.isInTurn(agent)
            let pending = await agents.conversation(of: agent).pendingRequests.count
            return !running && pending == 1
        })
        if queued {
            await f.agents.mutateQueue(agent, in: session) {
                $0 = PromptQueue(items: [QueuedPrompt(id: "q0", text: "earlier", queuedAt: ManagerFixture.now)], paused: true)
            }
        }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r1"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "instead"] })
        #expect(Self.denied(f.fake).count == 1)
        #expect(Self.interrupts(f.fake) == 0)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == (queued ? ["earlier"] : []))
        #expect(await f.manager.sendNowArmed.isEmpty)
        await finish(f, agent)
    }

    /// Denying several requests never announces the ones about to be denied as new (#700: a child's parent hears nothing).
    @Test(.timeLimit(.minutes(1)))
    func decliningSeveralRequestsAnnouncesNoneAgain() async throws {
        let second = FakeLine.permission(requestID: "r2", toolUseID: "t2", command: "pwd")
        let (f, session, agent) = try await fixture([Self.approval, second])
        defer { f.temp.remove() }
        let store = f.store
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "r1"))
        #expect(await TerminalProbe.eventually { await store.session(session.id)?.firstPendingRequest == nil })
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "instead"] })
        while let event = await events.next() {
            guard case .sessionUpserted(let updated) = event.event, updated.id == session.id else { continue }
            #expect(updated.firstPendingRequest?.request.requestID != "r2")
            if updated.firstPendingRequest == nil { break }
        }
        await finish(f, agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func decliningWithNoTurnRunningStartsTheTurn() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello", declining: "gone"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["hello"] })
        #expect(await f.manager.sendNowArmed.isEmpty)
        await finish(f, agent)
    }
}

extension DeclineAndSendTests {
    @Test(.timeLimit(.minutes(1)))
    func aCodexApprovalIsDeclinedAndTheTurnInterrupted() async throws {
        let f = try await CodexDaemonTests.Fixture.make()
        defer { f.base.temp.remove() }
        let session = try await f.codexSession()
        let agent = session.agents[0].id
        let recorded = try FakeCodex.scenario("approval-decline")
        let asked = try #require(recorded.firstIndex { $0.contains(#""method":"item/commandExecution/requestApproval""#) })
        let completed = try #require(recorded.last { $0.contains(#""method":"turn/completed""#) })
        try f.codex.enqueue(Array(recorded[...asked]) + [
            "#read", "#read", completed.replacingOccurrences(of: #""status":"completed""#, with: #""status":"interrupted""#), "#hang",
        ])
        try await f.prompt(session, "touch declined.txt")
        let agents = f.agents
        #expect(await f.eventually { await agents.conversation(of: agent).pendingRequests.map(\.id) == ["codex-0"] })
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "instead", declining: "codex-0"))
        #expect(await f.eventually { f.turnTexts() == ["touch declined.txt", "instead"] })
        let lines = f.codex.stdinLines()
        let interrupt = try #require(lines.firstIndex { $0.contains("turn/interrupt") })
        let decline = try #require(lines.firstIndex(of: #"{"id":0,"result":{"decision":"decline"}}"#))
        #expect(interrupt < decline)
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }
}
