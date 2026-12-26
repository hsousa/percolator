import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The tools for the agents of one session (#1454, ADR 0056): `agent_create`, `agent_close`, and agents in `session_plan`,
/// `session_send` and `session_list`.
@Suite(.timeLimit(.minutes(1))) struct AgentToolsTests {
    private typealias Rig = ToolConnectionTests.Rig
    private static let host = HostID(rawValue: "test")

    private static func run(_ context: any ToolContext, _ name: String, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, name, arguments: arguments)
        await harness.finish()
        return result
    }

    // MARK: agent_create

    @Test func anAddIsSentTrimmedAndTheAnswerNamesTheAgent() async throws {
        let context = FakeToolContext()
        let result = await Self.run(
            context, "agent_create", #"{"prompt": " review it \n", "name": " Reviewer ", "provider": " codex ", "model": "", "effort": "high", "completion": " the findings "}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("test:agent-2") == true && result.text?.contains("Review the diff") == true)
        #expect(await context.workspaceCalls == [.addAgent(prompt: "review it", name: "Reviewer", provider: "codex", effort: "high", completion: "the findings")])
    }

    @Test(arguments: [
        #"{}"#, #"{"prompt": " "}"#, #"{"prompt": 4}"#, #"{"prompt": "x", "project_root": true}"#, #"{"prompt": "x", "base": "main"}"#,
        #"{"prompt": "x", "model": "a\nb"}"#, #"{"prompt": "x", "completion": 4}"#, #"{"prompt": "x", "name": "a\nb"}"#,
    ])
    func aBadAddSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, "agent_create", arguments).isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func theAnswerSaysAWaitAndAPromptThatDidNotStart() async throws {
        let context = FakeToolContext()
        await context.answerAdds(with: .pending(planID: "p"))
        #expect(await Self.run(context, "agent_create", #"{"prompt": "x"}"#).text?.contains("later turn") == true)
        await context.answerAdds(with: .created(id: "test:a", name: nil, problem: "not signed in"))
        let text = await Self.run(context, "agent_create", #"{"prompt": "x"}"#).text ?? ""
        #expect(text.contains("test:a") && text.contains("not signed in") && text.contains("agent_close"))
    }

    @Test func theDescriptionsSayTheCheckoutIsSharedAndWhoDecides() throws {
        let create = try #require(WorkspaceTools.all.first { $0.name == "agent_create" })
        #expect(create.description.contains("same checkout") && create.description.contains("The person decides"))
        #expect(create.description.contains("never looser than yours"))
        let close = try #require(WorkspaceTools.all.first { $0.name == "agent_close" })
        #expect(close.description.contains("never another one"))
        #expect(McpServerLaunch.workspaceHint.contains("never revert, stash or discard changes you didn't make"))
    }

    /// #1622: an agent ran `codex exec` from its shell 13 times: the hint named `agent_create` without saying when to use it.
    /// Codex gets no hint, so the description says it too.
    @Test func theHintAndTheDescriptionSendAnotherProvidersWorkHereNotToItsCLI() throws {
        let create = try #require(WorkspaceTools.all.first { $0.name == "agent_create" })
        for text in [McpServerLaunch.workspaceHint, create.description] {
            #expect(text.contains("you need another provider's agent") && text.contains("never that provider's CLI (`codex exec`, `claude -p`)"))
        }
        #expect(create.description.contains("paths in `prompt`"))
        #expect(create.description.contains("(8 unless the person changed it)"))
    }

    // MARK: agent_close

    @Test func aCloseIsSentAndAWorkingAgentsRefusalSaysHowToStopIt() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, "agent_close", #"{"agent": " test:a "}"#).isError == false)
        #expect(await Self.run(context, "agent_close", #"{"agent": "test:a", "stop_work": true}"#).isError == false)
        #expect(await context.workspaceCalls == [.closeAgent("test:a", stopWork: false), .closeAgent("test:a", stopWork: true)])
        await context.fail(with: ToolError("The agent is still working.", code: .workRunning))
        let refused = await Self.run(context, "agent_close", #"{"agent": "test:a"}"#)
        #expect(refused.isError == true && refused.text?.contains("stop_work: true") == true)
        #expect(await Self.run(context, "agent_close", #"{"agent": "nocolon"}"#).isError == true)
        #expect(await context.workspaceCalls.count == 3, "a malformed id sends nothing")
    }

    // MARK: session_plan, session_send, session_list

    @Test func aPlanEntryCanBeAnAgent() async throws {
        let context = FakeToolContext()
        await context.answerPlans(with: SpawnPlan(
            id: "p", summary: "s", items: [SpawnPlanItem(id: "a", title: "t", purpose: "", workspace: .session), SpawnPlanItem(id: "b", title: "t", purpose: "")],
            state: .approved, requestedAt: Date(timeIntervalSince1970: 0)))
        let result = await Self.run(
            context, "session_plan",
            #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p", "agent": true}, {"title": "u", "purpose": "p", "agent": false}]}"#)
        #expect(result.text?.contains("1 session and 1 agent") == true && result.text?.contains("session_create or agent_create") == true)
        #expect(await context.workspaceCalls == [.plan(summary: "s", mode: .parallel, items: [
            SpawnPlanDraftItem(title: "t", purpose: "p", asAgent: true), SpawnPlanDraftItem(title: "u", purpose: "p"),
        ])])
        let bad = await Self.run(
            context, "session_plan",
            #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p", "agent": true, "project_root": true}]}"#)
        #expect(bad.isError == true)
        #expect(await context.workspaceCalls.count == 1)
    }

    @Test func aMessageNamesAnAgentOfThisSessionOrOfAnother() async throws {
        let context = FakeToolContext()
        let inside = await Self.run(context, "session_send", #"{"agent": "test:a", "text": "x"}"#)
        #expect(inside.text == "Delivered to test:a: it is working on it.")
        _ = await Self.run(context, "session_send", #"{"session": "test:s", "agent": "test:b", "text": "y"}"#)
        #expect(await context.workspaceCalls == [.send(to: nil, agent: "test:a", text: "x"), .send(to: "test:s", agent: "test:b", text: "y")])
        #expect(await Self.run(context, "session_send", #"{"agent": "nocolon", "text": "x"}"#).isError == true)
        #expect(await context.workspaceCalls.count == 2)
    }

    @Test func theListShowsTheAgentsBesideTheCallerAndThoseOfASharedSession() async throws {
        let context = FakeToolContext()
        let project = ProjectID(host: Self.host, local: "p")
        func agent(_ local: String, _ name: String? = nil, caller: Bool? = nil, added: Bool? = nil, outcome: SessionOutcome? = nil, turn: AgentTurnState? = nil) -> AgentDigest {
            AgentDigest(
                id: AgentID(host: Self.host, local: local), name: name, provider: .claude, turn: turn, outcome: outcome, isCaller: caller, isAddedByCaller: added)
        }
        func session(_ local: String, _ agents: [AgentDigest]?) -> SessionDigest {
            SessionDigest(
                id: SessionID(host: Self.host, local: local), name: local, projectID: project, projectName: "snout", status: .idle, agents: agents)
        }
        await context.setListAnswer([
            session("mine", [
                agent("a", caller: true),
                agent("b", "Review\nit", added: true, outcome: SessionOutcome(state: .done, summary: "looks fine", at: .distantPast)),
            ]),
            session("lone", [agent("c", "hidden")]),
            session("old", nil),
        ])
        let lines = try #require(await Self.run(context, "session_list", "{}").text).components(separatedBy: "\n")
        #expect(lines[0].hasSuffix("[idle] (this session)"))
        #expect(lines[1] == #"  agent test:a "claude" (claude) [idle] (you)"#)
        #expect(lines[2] == #"  agent test:b "Review it" (claude) [idle] (added by you) reported done: looks fine"#)
        #expect(lines.count == 5, "one agent alone in another session needs no line")
    }

    // MARK: Through the daemon

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func anAgentIsAddedListedMessagedAndClosedThroughTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        let context = try await Self.session(rig)
        #expect(try await context.addAgent(prompt: "wait for me", name: nil, provider: nil, model: nil, effort: nil, completion: nil) == .pending(
            planID: try #require(await rig.f.store.session(rig.mine.id)?.plan?.id)))
        _ = try await rig.f.manager.revokePlan(rig.mine.id)
        try await rig.f.store.updateSession(rig.mine.id) { $0.spawnGrant = .allow }
        guard case let .created(id, name, problem) = try await context.addAgent(prompt: "review the diff", name: "Reviewer", provider: nil, model: nil, effort: nil, completion: nil)
        else { Issue.record("expected an agent"); return }
        #expect(name?.isEmpty == false && problem == nil)
        let list = try #require(await Self.run(context, "session_list", "{}").text)
        #expect(list.contains("agent \(id)") && list.contains("(added by you)") && list.contains("(you)"))
        // Draining: it is queued at once, without a turn.
        await rig.f.manager.setDraining(true)
        #expect(try await context.sendSession(to: nil, agent: id, text: "hello").status == .queued)
        await rig.f.manager.setDraining(false)
        await #expect(throws: ToolError.self) { try await context.closeAgent(rig.mine.agents[0].id.description, stopWork: true) }
        try await context.closeAgent(id, stopWork: true)
        #expect(await rig.f.store.session(rig.mine.id)?.agents.map(\.id) == rig.mine.agents.map(\.id))
    }
}
