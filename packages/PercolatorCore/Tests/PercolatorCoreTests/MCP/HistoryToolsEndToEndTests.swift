import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The history tools (#1150, ADR 0037) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig): an agent
/// finds and reads another session's conversation; a daemon without a history database answers why.
@Suite(.timeLimit(.minutes(1))) struct HistoryToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func harness(_ rig: Rig) async throws -> MCPHarness {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        let session = DaemonSession(socket: rig.socket, token: token, sessionID: rig.mine.id, agentID: scope.agentID)
        return MCPHarness(context: session)
    }

    @Test func anAgentFindsAndReadsAnotherSessionsConversation() async throws {
        let rig = try await ToolConnectionTests.rig(recordConversations: true)
        defer { Task { await rig.teardown() } }
        let agent = try #require(rig.other.agents.first?.id)
        rig.f.agents.hub.publish(HistorySearchTests.said("the flaky quokka test"), for: agent)
        rig.f.agents.hub.publish(ConversationLogTests.turnEnd(), for: agent)
        rig.f.agents.conversations.recorder.finish(agent)
        let harness = try await Self.harness(rig)

        let found = await harness.callTool(id: 1, "history_search", arguments: #"{"query": "quokka"}"#)
        #expect(found.isError == false, "\(found.text ?? "")")
        #expect(found.text?.contains("session \(rig.other.id) \"other\"") == true, "\(found.text ?? "")")
        let read = await harness.callTool(id: 2, "history_read", arguments: #"{"session": "\#(rig.other.id)"}"#)
        #expect(read.isError == false, "\(read.text ?? "")")
        #expect(read.text?.contains("\n    the flaky quokka test") == true, "\(read.text ?? "")")
        await harness.finish()
    }

    @Test func withoutAHistoryDatabaseBothSayWhy() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let harness = try await Self.harness(rig)
        for (id, (name, arguments)) in [("history_search", #"{"query": "x"}"#), ("history_read", #"{"session": "\#(rig.mine.id)"}"#)].enumerated() {
            let result = await harness.callTool(id: id + 1, name, arguments: arguments)
            #expect(result.isError == true, "\(name)")
            #expect(result.text?.contains("history database isn't open") == true, "\(name): \(result.text ?? "")")
        }
        await harness.finish()
    }
}
