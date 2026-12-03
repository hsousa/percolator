import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_create` (#699, ADR 0012) and `session_plan` (#1069, ADR 0032): an agent asks for child sessions; the daemon starts them
/// when an approved plan covers them, else waits for the person. The daemon admits both only for the tool's own session.
@Suite(.timeLimit(.minutes(1))) struct SessionCreateToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "session_create", arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func aRequestIsSentAndTheAnswerNamesTheChild() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"prompt": "  fix the flaky test \n", "base": "dev", "project_root": false, "provider": "codex", "completion": " include the PR number "}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("test:child-1") == true)
        #expect(result.text?.contains("Fix the flaky test") == true)
        #expect(await context.workspaceCalls == [.spawn(prompt: "fix the flaky test", base: "dev", projectRoot: false, provider: "codex", model: nil, effort: nil, completion: "include the PR number")])
    }

    @Test func onlyThePromptIsRequired() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"prompt": "do it"}"#).isError == false)
        #expect(await context.workspaceCalls == [.spawn(prompt: "do it", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil)])
    }

    @Test(arguments: [
        #"{}"#, #"{"prompt": ""}"#, #"{"prompt": "   "}"#, #"{"prompt": 4}"#, #"{"prompt": "x", "base": 1}"#, #"{"prompt": "x", "project_root": "yes"}"#,
        #"{"prompt": "x", "provider": 3}"#, #"{"prompt": "x", "extra": true}"#, #"{"prompt": "x", "base": "a\nb"}"#,
        #"{"prompt": "x", "model": 3}"#, #"{"prompt": "x", "effort": true}"#, #"{"prompt": "x", "model": "a\nb"}"#,
        #"{"prompt": "x", "effort": "a\nb"}"#,
    ])
    func aBadArgumentSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, arguments).isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func modelAndEffortAreSentTrimmedAndBlankOnesAreOmitted() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"prompt": "x", "model": " haiku ", "effort": "low"}"#).isError == false)
        #expect(await Self.run(context, #"{"prompt": "y", "model": "  ", "effort": ""}"#).isError == false)
        #expect(await context.workspaceCalls == [
            .spawn(prompt: "x", base: nil, projectRoot: nil, provider: nil, model: "haiku", effort: "low"),
            .spawn(prompt: "y", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil),
        ])
    }

    @Test func theDescriptionSaysTheChildGetsTheHostDefaultNotTheParentsModel() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_create" })
        #expect(tool.description.contains("host default") && tool.description.contains("not this session's"))
        let schema = String(decoding: try JSONEncoder().encode(tool.inputSchema), as: UTF8.self)
        #expect(schema.contains(#""model""#) && schema.contains(#""effort""#))
    }

    @Test func aTooLongPromptSendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: SessionSpawnParams.maxPromptBytes + 1)
        #expect(await Self.run(context, #"{"prompt": "\#(long)"}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aDaemonRefusalIsTheToolErrorText() async throws {
        let context = FakeToolContext()
        await context.fail(with: ToolError("The person didn't allow this session to create a session"))
        let result = await Self.run(context, #"{"prompt": "x"}"#)
        #expect(result.isError == true)
        #expect(result.text?.contains("didn't allow") == true)
    }

    @Test func theDescriptionSaysThePersonDecidesAndToAskOnlyForSeparateWork() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_create" })
        #expect(tool.description.contains("person"))
        #expect(tool.description.contains("separate"))
    }

    /// #1233: a child is its own worktree and branch; work on the caller's branch goes to its own sub-agents.
    @Test func theDescriptionsSteerChildrenToStandaloneWorkAndBranchWorkToSubAgents() throws {
        let create = try #require(WorkspaceTools.all.first { $0.name == "session_create" })
        #expect(create.description.contains("stands on its own"))
        #expect(create.description.contains("its own branch"))
        #expect(create.description.contains("sub-agents"))
        let plan = try #require(WorkspaceTools.all.first { $0.name == "session_plan" })
        #expect(plan.description.contains("standalone work"))
    }

    @Test func theDescriptionsNameSessionReportAsTheCompletionChannel() throws {
        let create = try #require(WorkspaceTools.all.first { $0.name == "session_create" })
        let report = try #require(WorkspaceTools.all.first { $0.name == "session_report" })
        for tool in [create, report] {
            #expect(tool.description.contains("session_report"), "\(tool.name)")
            #expect(tool.description.contains("session_send"), "\(tool.name)")
        }
    }

    @Test func aBlankCompletionIsOmittedAndAnOverlongOrWrongTypedOneSendsNothing() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"prompt": "do it", "completion": "  "}"#).isError == false)
        #expect(await context.workspaceCalls == [.spawn(prompt: "do it", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil)])
        let bad = FakeToolContext()
        let long = String(repeating: "a", count: SessionSpawnParams.maxCompletionBytes + 1)
        #expect(await Self.run(bad, #"{"prompt": "x", "completion": "\#(long)"}"#).isError == true)
        #expect(await Self.run(bad, #"{"prompt": "x", "completion": 4}"#).isError == true)
        #expect(await bad.workspaceCalls.isEmpty)
    }

    @Test func aPendingAnswerSaysTheAgentHearsLater() async throws {
        let context = FakeToolContext()
        await context.answerSpawns(with: .pending(planID: "p"))
        let result = await Self.run(context, #"{"prompt": "x"}"#)
        #expect(result.isError == false)
        #expect(result.text?.contains("later turn") == true, "\(result.text ?? "")")
    }

    @Test func theDescriptionPointsAtSessionPlanAndSaysTheCallNeverWaits() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_create" })
        #expect(tool.description.contains("session_plan") && tool.description.contains("never waits"))
        #expect(!tool.description.contains("45 seconds"))
    }

    // MARK: session_plan

    private static func plan(_ context: FakeToolContext, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "session_plan", arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func aPlanIsSentWithItsItemsAndAPendingAnswerSaysSo() async throws {
        let context = FakeToolContext()
        let result = await Self.plan(context, ##"{"summary": " work  the epic ", "mode": "sequential", "sessions": [{"title": " #1 ", "purpose": "wire", "provider": "codex", "model": " m ", "project_root": true}, {"title": "#2", "purpose": "ui"}]}"##)
        #expect(result.isError == false)
        #expect(result.text?.contains("waiting for the person") == true, "\(result.text ?? "")")
        #expect(await context.workspaceCalls == [.plan(summary: "work the epic", mode: .sequential, items: [
            SpawnPlanDraftItem(title: "#1", purpose: "wire", provider: .codex, model: "m", projectRoot: true),
            SpawnPlanDraftItem(title: "#2", purpose: "ui"),
        ])])
    }

    @Test func anApprovedPlanSaysToStartEachSession() async throws {
        let context = FakeToolContext()
        await context.answerPlans(with: SpawnPlan(
            id: "p", summary: "s", items: [SpawnPlanItem(id: "i", title: "t", purpose: "")], state: .approved, approvedBy: .policy,
            requestedAt: Date(timeIntervalSince1970: 0)
        ))
        let result = await Self.plan(context, #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p"}]}"#)
        #expect(result.text?.contains("approved") == true && result.text?.contains("session_create") == true, "\(result.text ?? "")")
    }

    @Test(arguments: [
        #"{}"#, #"{"summary": "s", "mode": "later", "sessions": [{"title": "t", "purpose": "p"}]}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": []}"#, #"{"summary": "s", "mode": "parallel", "sessions": "x"}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": [{"purpose": "p"}]}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "  ", "purpose": "p"}]}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p", "prompt": "x"}]}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p", "model": "a\nb"}]}"#,
        #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "t", "purpose": "p"}], "extra": 1}"#,
    ])
    func aBadPlanSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        #expect(await Self.plan(context, arguments).isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aPlanPastTheMaximumSendsNothing() async throws {
        let context = FakeToolContext()
        let items = Array(repeating: #"{"title": "t", "purpose": "p"}"#, count: SpawnPlan.maxItems + 1).joined(separator: ",")
        #expect(await Self.plan(context, #"{"summary": "s", "mode": "parallel", "sessions": [\#(items)]}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    // MARK: Through the daemon

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func theDaemonRefusesAnotherSessionsSpawnOrPlan() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        for request in [
            Request.sessionSpawn(SessionSpawnParams(sessionID: rig.other.id, prompt: "Theirs", projectRoot: true)),
            .sessionPlan(SessionPlanParams(sessionID: rig.other.id, summary: "s", mode: .parallel, items: [SpawnPlanDraftItem(title: "t", purpose: "p")])),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
        #expect(await rig.f.store.session(rig.other.id)?.plan == nil)
    }

    @Test func aToolCannotAnswerItsOwnPlanEndItOrSetAPolicy() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        for request in [
            Request.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: rig.mine.id, planID: "p", answer: .allow)),
            .sessionRevokePlan(SessionTarget(sessionID: rig.mine.id)),
            .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: rig.mine.projectID, value: .allow)),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
    }

    @Test func aSpawnWaitsInThePlanAndAnAllowStartsItThroughTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let result = await harness.callTool(id: 1, "session_create", arguments: #"{"prompt": "fix it", "project_root": true, "model": "haiku", "effort": "low"}"#)
        #expect(result.isError == false, "\(result.text ?? "")")
        #expect(result.text?.contains("later turn") == true, "\(result.text ?? "")")
        let plan = try #require(await rig.f.store.session(rig.mine.id)?.plan)
        #expect(plan.isPending && plan.items.count == 1 && plan.items[0].isImplicit)
        try await rig.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: rig.mine.id, planID: plan.id, answer: .allow))
        await harness.finish()
        let child = try #require(await rig.f.store.children(of: rig.mine.id).first)
        #expect(child.agents.first?.settings == AgentSettings(model: "haiku", effort: "low"))
        #expect(await rig.f.store.children(of: rig.other.id).isEmpty)
    }

    @Test func aPlanThroughTheDaemonIsStoredPending() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let result = await harness.callTool(id: 1, "session_plan", arguments: #"{"summary": "epic", "mode": "parallel", "sessions": [{"title": "a", "purpose": "p"}, {"title": "b", "purpose": "q", "project_root": true}]}"#)
        await harness.finish()
        #expect(result.isError == false, "\(result.text ?? "")")
        let plan = try #require(await rig.f.store.session(rig.mine.id)?.plan)
        #expect(plan.isPending && plan.summary == "epic" && plan.mode == .parallel && plan.items.map(\.title) == ["a", "b"])
        #expect(plan.items[1].workspace == .root)
    }
}
