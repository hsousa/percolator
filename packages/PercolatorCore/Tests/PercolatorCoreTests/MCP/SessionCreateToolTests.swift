import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_create` (#699, ADR 0012): an agent asks for a child session; the person approves (or a budget covers it) in the
/// daemon. The daemon admits `session.spawn` from a tool connection only for its own session.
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

    // MARK: Through the daemon

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func theDaemonRefusesAnotherSession() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        let request = Request.sessionSpawn(SessionSpawnParams(sessionID: rig.other.id, prompt: "Theirs", projectRoot: true))
        guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); return }
        #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        #expect(await rig.f.manager.pendingSpawnApprovals().isEmpty)
    }

    @Test func aToolCannotAnswerItsOwnApprovalOrRevokeABudget() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        for request in [
            Request.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "r", answer: .allow)),
            .sessionRevokeSpawnBudget(SessionTarget(sessionID: rig.mine.id)),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
    }

    @Test func anApprovedSpawnCreatesAChildThroughTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let call = Task { await harness.callTool(id: 1, "session_create", arguments: #"{"prompt": "fix it", "project_root": true, "model": "haiku", "effort": "low"}"#) }
        _ = await waitFor { await !rig.f.manager.pendingSpawnApprovals().isEmpty }
        let request = try #require(await rig.f.manager.pendingSpawnApprovals().first)
        #expect(request.sessionID == rig.mine.id)
        try await rig.f.manager.answerSpawnApproval(SpawnApprovalAnswerParams(requestID: request.id, answer: .allow))
        let result = await call.value
        await harness.finish()
        #expect(result.isError == false, "\(result.text ?? "")")
        let children = await rig.f.store.children(of: rig.mine.id)
        let child = try #require(children.first)
        #expect(child.agents.first?.settings == AgentSettings(model: "haiku", effort: "low"))
        #expect(result.text?.contains(child.id.description) == true, "\(result.text ?? "")")
        #expect(await rig.f.store.children(of: rig.other.id).isEmpty)
    }

    @Test func aDeniedSpawnIsAToolError() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let call = Task { await harness.callTool(id: 1, "session_create", arguments: #"{"prompt": "fix it", "project_root": true}"#) }
        _ = await waitFor { await !rig.f.manager.pendingSpawnApprovals().isEmpty }
        let request = try #require(await rig.f.manager.pendingSpawnApprovals().first)
        try await rig.f.manager.answerSpawnApproval(SpawnApprovalAnswerParams(requestID: request.id, answer: .deny))
        let result = await call.value
        await harness.finish()
        #expect(result.isError == true)
        #expect(result.text?.contains("didn't allow") == true, "\(result.text ?? "")")
        #expect(await rig.f.store.children(of: rig.mine.id).isEmpty)
    }
}
