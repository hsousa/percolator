import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `session_rename` (#612): an agent renames its own session (title only) when the person asks; the daemon admits
/// `session.rename` from a tool connection only for its own session and without a branch.
@Suite(.timeLimit(.minutes(1))) struct SessionRenameToolTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func run(_ context: FakeToolContext, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, "session_rename", arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func theTitleIsTrimmedAndSent() async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, #"{"title": "  Queue Rows  "}"#)
        #expect(result.isError == false)
        #expect(result.text == #"Renamed this session to "Queue Rows"."#)
        #expect(await context.workspaceCalls == [.rename("Queue Rows")])
    }

    @Test func aTrailingNewlineIsTrimmed() async throws {
        let context = FakeToolContext()
        #expect(await Self.run(context, #"{"title": "Fix login flow\n"}"#).isError == false)
        #expect(await context.workspaceCalls == [.rename("Fix login flow")])
    }

    @Test(arguments: [#"{}"#, #"{"title": ""}"#, #"{"title": "   "}"#, #"{"title": "a\nb"}"#, #"{"title": 3}"#, #"{"title": "x", "branch": "b"}"#])
    func aBadArgumentSendsNothing(arguments: String) async throws {
        let context = FakeToolContext()
        let result = await Self.run(context, arguments)
        #expect(result.isError == true, "\(arguments)")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aTooLongTitleSendsNothing() async throws {
        let context = FakeToolContext()
        let long = String(repeating: "a", count: WorkspaceTools.maxSessionTitleLength + 1)
        #expect(await Self.run(context, #"{"title": "\#(long)"}"#).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    private static func session(_ rig: Rig) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
    }

    /// Through the real daemon: the rename is the request-origin one, so a pending name and a re-title marker are cleared.
    @Test func theToolRenamesItsOwnSessionAndClearsPendingNaming() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        _ = try await rig.f.store.updateSession(rig.mine.id) {
            $0.namePending = true
            $0.retitle = Retitle(turnsLeft: 3, renameBranch: false, prompt: "/ptr:done")
        }
        let harness = MCPHarness(context: try await Self.session(rig))
        let result = await harness.callTool(id: 1, "session_rename", arguments: #"{"title": "Queue Rows"}"#)
        await harness.finish()
        #expect(result.isError == false, "\(result.text ?? "")")
        let stored = try #require(await rig.f.store.session(rig.mine.id))
        #expect(stored.name == "Queue Rows")
        #expect(stored.namePending == nil)
        #expect(stored.retitle == nil)
        #expect(await rig.f.store.session(rig.other.id)?.name == rig.other.name)
    }

    /// A connection that skips the tool: another session's rename, or any branch rename, is refused.
    @Test func theDaemonRefusesAnotherSessionOrABranch() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let (client, response) = try await ToolConnectionTests.hello(rig, kind: .tool, token: token)
        defer { Task { await client.close() } }
        guard case .welcome = response else { Issue.record("expected welcome, got \(response)"); return }
        for request: Request in [
            .sessionRename(SessionRenameParams(sessionID: rig.other.id, name: "Theirs")),
            .sessionRename(SessionRenameParams(sessionID: rig.mine.id, name: "Mine", branch: "mine")),
            .sessionRename(SessionRenameParams(sessionID: rig.mine.id, branch: "mine")),
        ] {
            guard case .failure(let error) = try await client.request(request) else { Issue.record("\(request) passed"); continue }
            #expect(error.message.contains("not allowed for this tool"), "\(error.message)")
        }
        #expect(await rig.f.store.session(rig.other.id)?.name == rig.other.name)
        #expect(await rig.f.store.session(rig.mine.id)?.name == rig.mine.name)
    }
}
