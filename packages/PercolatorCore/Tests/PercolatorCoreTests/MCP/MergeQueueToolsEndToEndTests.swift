import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The merge queue tools (#1591) through `DaemonSession` against a real daemon: its own session's work only, and nothing
/// that is the person's.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueToolsEndToEndTests {
    private static func session(_ rig: ToolConnectionTests.Rig, claiming sessionID: SessionID? = nil) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: sessionID ?? rig.mine.id, agentID: scope.agentID)
    }

    @Test func eachToolReachesTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig))
        // This rig's daemon has no queue and says so, past the tool scope.
        for (id, call) in [("merge_queue_status", "{}"), ("merge_queue_submit", #"{"summary": "Fixed it"}"#), ("merge_queue_remove", "{}")].enumerated() {
            let result = await harness.callTool(id: id + 1, call.0, arguments: call.1)
            #expect(result.isError == true && result.text == "The merge queue isn't available", "\(call.0): \(result.text ?? "")")
        }
        await harness.finish()
    }

    @Test func anotherSessionsWorkIsRefusedByTheDaemon() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = MCPHarness(context: try await Self.session(rig, claiming: rig.other.id))
        for (id, call) in [("status", "{}"), ("submit", #"{"summary": "Fixed it"}"#), ("remove", "{}")].enumerated() {
            let result = await harness.callTool(id: id + 1, "merge_queue_\(call.0)", arguments: call.1)
            #expect(result.isError == true && result.text == "mergeQueue.\(call.0) is not allowed for this tool", "\(result.text ?? "")")
        }
        await harness.finish()
    }
}
