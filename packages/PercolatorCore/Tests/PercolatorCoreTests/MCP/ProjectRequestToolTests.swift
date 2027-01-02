import Foundation
@testable import PercolatorMCPKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project_request` (#1732, ADR 0078): arguments into the request, and what the agent reads back.
@Suite(.timeLimit(.minutes(1))) struct ProjectRequestToolTests {
    private static func session(_ rig: ToolConnectionTests.Rig, claiming sessionID: SessionID? = nil) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: sessionID ?? rig.mine.id, agentID: scope.agentID)
    }

    @Test func whatIsAskedReachesTheDaemon() async throws {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        for (id, arguments) in [
            #"{"action": "folder", "folder": "/a", "reason": " why "}"#,
            #"{"action": "clone", "url": "o/r", "name": "N", "space": "Work", "location": "~/Work", "reason": "r"}"#,
            #"{"action": "create", "name": "N", "space": " ", "reason": "r"}"#,
        ].enumerated() {
            let result = await harness.callTool(id: id, "project_request", arguments: arguments)
            #expect(result.isError == false && result.text?.contains("later turn") == true, "\(result.text ?? "")")
        }
        #expect(await context.projectRequests == [
            ["folder", "/a", nil, nil, nil, nil, "why"], ["clone", nil, "o/r", "N", "Work", "~/Work", "r"], ["create", nil, nil, "N", nil, nil, "r"],
        ])
        await harness.finish()
    }

    @Test func aFolderThatIsAProjectIsNamed() async throws {
        let context = FakeToolContext()
        let id = ProjectID(host: HostID(rawValue: "mac"), local: "p")
        await context.setProjectRequestAnswer(ProjectRequested(project: .init(id: id, name: "Widgets", path: "/w", space: "Work")))
        let harness = MCPHarness(context: context)
        let text = await harness.callTool(id: 1, "project_request", arguments: #"{"action": "folder", "folder": "/w", "reason": "r"}"#).text ?? ""
        #expect(text.contains("project already") && text.contains("\"Widgets\" (\(id)) at /w in the space \"Work\""), "\(text)")
        await harness.finish()
    }

    @Test(arguments: [
        #"{"action": "delete", "reason": "r"}"#, #"{"action": "folder", "reason": "r"}"#, #"{"action": "clone", "reason": "r"}"#,
        #"{"action": "create", "reason": "r"}"#, #"{"action": "folder", "folder": "/a"}"#, #"{"action": "folder", "folder": "/a", "reason": "  "}"#,
        #"{"action": "folder", "folder": "/a", "url": "o/r", "reason": "r"}"#, #"{"action": "folder", "folder": "/a", "location": "/b", "reason": "r"}"#,
        #"{"action": "create", "name": "a", "force": true, "reason": "r"}"#,
    ])
    func badArgumentsAskNobody(arguments: String) async throws {
        let context = FakeToolContext()
        let harness = MCPHarness(context: context)
        #expect(await harness.callTool(id: 1, "project_request", arguments: arguments).isError == true)
        #expect(await context.projectRequests.isEmpty)
        await harness.finish()
    }

    /// Through a real daemon: stored for the person, and another session's is refused.
    @Test func itAsksForItsOwnSessionOnly() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let arguments = #"{"action": "create", "name": "moon", "reason": "I need it"}"#
        let mine = MCPHarness(context: try await Self.session(rig))
        let asked = await mine.callTool(id: 1, "project_request", arguments: arguments)
        #expect(asked.isError == false, "\(asked.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.projectRequests?.map(\.name) == ["moon"])
        await mine.finish()
        let foreign = MCPHarness(context: try await Self.session(rig, claiming: rig.other.id))
        #expect(await foreign.callTool(id: 1, "project_request", arguments: arguments).isError == true)
        #expect(await rig.f.store.session(rig.other.id)?.projectRequests == nil)
        await foreign.finish()
    }
}
