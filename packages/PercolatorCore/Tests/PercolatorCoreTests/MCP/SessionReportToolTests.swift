import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_report` (#698): an agent says its work is done, blocked or failed; the daemon admits `session.report` from a
/// tool connection only for its own session.
@Suite(.timeLimit(.minutes(1))) struct SessionReportToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "session_report", arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func aReportIsTrimmedAndSent() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"state": "blocked", "summary": "  needs the API key \n"}"#)
        #expect(result.isError == false)
        #expect(result.text == #"Reported this session as blocked: "needs the API key"."#)
        #expect(await context.workspaceCalls == [.report(.blocked, "needs the API key")])
    }

    @Test func confirmIsSentWithTheReport() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"state": "done", "summary": "shipped", "confirm": true}"#)
        #expect(result.isError == false)
        #expect(await context.workspaceCalls == [.report(.done, "shipped", confirm: true)])
    }

    @Test func aHandoffIsSentAndAnsweredLikeAnyReport() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"state": "handoff", "summary": "run /ptr:done to land it"}"#)
        #expect(result.isError == false)
        #expect(result.text == #"Reported this session as handoff: "run /ptr:done to land it"."#)
        #expect(await context.workspaceCalls == [.report(.handoff, "run /ptr:done to land it")])
    }

    /// #1120: the daemon's "work is left" answer is a warning to act on, not a failed call.
    @Test func anUnconfirmedDoneAnswersTheDaemonsWarningWithoutAnError() async throws {
        let context = FakeToolContext()
        await context.answerReports(with: .unconfirmed("2 files uncommitted. Not stored: report handoff or confirm."))
        let result = await Self.run(context, #"{"state": "done", "summary": "x"}"#)
        #expect(result.isError == false)
        #expect(result.text == "Not reported yet: 2 files uncommitted. Not stored: report handoff or confirm.")
    }

    @Test(arguments: [
        #"{"state": "done", "summary": "x", "confirm": "yes"}"#, #"{"state": "done", "summary": "x", "confirm": 1}"#,
        #"{}"#, #"{"state": "done"}"#, #"{"summary": "x"}"#, #"{"state": "meh", "summary": "x"}"#, #"{"state": 1, "summary": "x"}"#,
        #"{"state": "done", "summary": ""}"#, #"{"state": "done", "summary": "   "}"#, #"{"state": "done", "summary": 4}"#,
        #"{"state": "done", "summary": "x", "extra": true}"#,
    ])
    func aBadArgumentSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aTooLongSummarySendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: SessionOutcome.maxSummaryLength + 1)
        #expect(await Self.run(context, #"{"state": "done", "summary": "\#(long)"}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func theDescriptionSaysToReportOnlyWhenReallyFinishedOrStuck() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_report" })
        #expect(tool.description.contains("not after every turn"))
    }

    /// #1120: the description tells `done` from `handoff` with hand-off endings, and names `confirm`.
    @Test func theDescriptionTellsDoneFromAHandoff() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_report" })
        for phrase in ["`handoff`", "review the diff and commit", "try it on a device", "`confirm`"] {
            #expect(tool.description.contains(phrase), "\(phrase)")
        }
        #expect(McpServerLaunch.workspaceHint.contains("handoff"))
    }

    /// #1014: every agent is told, in every project, to end finished work with a report: the tool description (the only
    /// text Codex sees) and Claude's launch hint carry the rule; the MCP instructions don't repeat the hint.
    @Test func everyAgentIsToldToEndFinishedWorkWithAReport() throws {
        let tool = try #require(WorkspaceTools.all.first { $0.name == "session_report" })
        #expect(!MCPServer.instructions.contains("session_report"))
        for text in [tool.description, McpServerLaunch.workspaceHint] {
            #expect(text.contains("call `session_report` as your last step"), "\(text.prefix(80))")
        }
    }

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    @Test func theToolReportsItsOwnSessionThroughTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        let result = await harness.callTool(id: 1, "session_report", arguments: #"{"state": "done", "summary": "All green"}"#)
        await harness.finish()
        #expect(result.isError == false, "\(result.text ?? "")")
        let stored = try #require(await rig.f.store.session(rig.mine.id))
        #expect(stored.outcome?.state == .done)
        #expect(stored.outcome?.summary == "All green")
        #expect(await rig.f.store.session(rig.other.id)?.outcome == nil)
    }

    /// #1120: a `done` with uncommitted work in the checkout comes back as the daemon's warning, stored only once confirmed.
    @Test func anUnconfirmedDoneThroughTheDaemonIsAWarningUntilConfirmed() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let project = try #require(await rig.f.store.project(rig.mine.projectID))
        let folder = rig.mine.workspace(in: project)
        try GitFixture.write("edited\n", to: "README.md", in: folder)
        let harness = MCPHarness(context: try await Self.session(rig))
        let warned = await harness.callTool(id: 1, "session_report", arguments: #"{"state": "done", "summary": "All green"}"#)
        #expect(warned.isError == false, "\(warned.text ?? "")")
        #expect(warned.text?.contains("1 file uncommitted") == true, "\(warned.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.outcome == nil)
        let confirmed = await harness.callTool(
            id: 2, "session_report", arguments: #"{"state": "done", "summary": "All green", "confirm": true}"#
        )
        await harness.finish()
        #expect(confirmed.isError == false, "\(confirmed.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.outcome?.state == .done)
    }

    @Test func theDaemonRefusesAnotherSession() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        let request = Request.sessionReport(SessionReportParams(sessionID: rig.other.id, state: .done, summary: "Theirs"))
        guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); return }
        #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        #expect(await rig.f.store.session(rig.other.id)?.outcome == nil)
    }
}
