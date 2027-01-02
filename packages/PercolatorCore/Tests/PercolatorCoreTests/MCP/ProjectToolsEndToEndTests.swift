import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `project_settings` (#1382) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig): an agent reads and
/// writes its own project's settings; a command it sets stays withheld; another session's id is refused by the daemon.
@Suite(.timeLimit(.minutes(1))) struct ProjectToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func session(_ rig: Rig, claiming sessionID: SessionID? = nil) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: sessionID ?? rig.mine.id, agentID: scope.agentID)
    }

    @Test func anAgentReadsAndWritesItsProjectsSettings() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))

        let read = await harness.callTool(id: 1, "project_settings")
        #expect(read.isError == false, "\(read.text ?? "")")
        #expect(read.text?.contains("\n- worktrees.setup.wait: false (global or built-in)") == true, "\(read.text ?? "")")

        let wrote = await harness.callTool(
            id: 2, "project_settings", arguments: #"{"set": {"worktrees.setup.wait": true, "worktrees.setup.command": "make deps"}}"#)
        #expect(wrote.isError == false, "\(wrote.text ?? "")")
        let text = wrote.text ?? ""
        #expect(text.contains("\n- worktrees.setup.wait: true (user)"), "\(text)")
        #expect(text.contains("Withheld until the person trusts them in the trust sheet") && text.contains(": worktrees.setup.command."), "\(text)")
        let local = try String(contentsOf: rig.f.repo.appending(path: ".percolator.local.json"), encoding: .utf8)
        #expect(local.contains("make deps"))
        await harness.finish()
    }

    @Test func anotherSessionsSettingsAreRefusedByTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig, claiming: rig.other.id))
        let result = await harness.callTool(id: 1, "project_settings")
        #expect(result.isError == true)
        #expect(result.text == "project.settings is not allowed for this tool", "\(result.text ?? "")")
        await harness.finish()
    }

    /// `project_setup_test` (#1383): the setup chat gets its answer; any other agent is refused.
    @Test func onlyTheSetupChatTestsTheSetup() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let mine = MCPHarness(context: try await Self.session(rig))
        let refused = await mine.callTool(id: 1, "project_setup_test")
        #expect(refused.isError == true)
        #expect(refused.text?.contains("Only the project's setup chat") == true, "\(refused.text ?? "")")
        let notRecorded = await mine.callTool(id: 2, "project_setup_files")
        #expect(notRecorded.text?.contains("Only the project's setup chat") == true, "\(notRecorded.text ?? "")")
        await mine.finish()

        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.mine.projectID, key: .setupCopy, user: .set(.strings(["missing.env"]))))
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Here is what I suggest"))
        let chat = try await rig.f.manager.setUpProject(rig.mine.projectID)
        let agent = try #require(chat.agentID)
        let token = await rig.tokens.mint(scope: ToolScope(sessionID: chat.session.id, agentID: agent))
        let setup = MCPHarness(context: DaemonSession(socket: rig.socket, token: token, sessionID: chat.session.id, agentID: agent))
        let result = await setup.callTool(id: 1, "project_setup_test")
        #expect(result.text?.contains("Nothing copied for missing.env") == true, "\(result.text ?? "")")
        await rig.f.manager.notePersonAnswered(agent)
        #expect(await setup.callTool(id: 2, "project_setup_files", arguments: #"{"files": ["a"]}"#).isError == false)
        #expect(await rig.f.store.project(rig.mine.projectID)?.setupRecord?.files?.map(\.path) == ["a"])
        await setup.finish()
    }
}
