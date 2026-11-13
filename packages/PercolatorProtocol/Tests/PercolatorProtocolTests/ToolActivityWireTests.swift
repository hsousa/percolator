import Foundation
import Testing
@testable import PercolatorProtocol

/// 97 (#586): `toolActivity` events say what a running tool is doing (elapsed time, a permission check) and fold into
/// `Conversation.toolActivity`, never into `items`. Tolerant decode; the map is omitted while empty.
@Suite(.timeLimit(.minutes(1))) struct ToolActivityWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    private func use(_ id: String) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: "m-\(id)", parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(ToolUse(id: id, name: "Bash", input: .null))]))
    }

    @Test func eventGoldenJSONRoundTrips() throws {
        let event = AgentEvent.toolActivity(ToolActivity(toolUseID: "toolu_1", elapsedSeconds: 120, checkingPermission: true))
        let golden = #"{"type":"toolActivity","value":{"checkingPermission":true,"elapsedSeconds":120,"toolUseID":"toolu_1"}}"#
        #expect(try json(event) == golden)
        #expect(try decode(AgentEvent.self, golden) == event)
        #expect(try json(AgentEvent.toolActivity(ToolActivity(toolUseID: "t"))) == #"{"type":"toolActivity","value":{"toolUseID":"t"}}"#)
    }

    @Test func malformedFieldsDecodeAsNilAndAMissingIDIsUnrecognized() throws {
        let raw = #"{"type":"toolActivity","value":{"toolUseID":"t","elapsedSeconds":"long","checkingPermission":"yes"}}"#
        #expect(try decode(AgentEvent.self, raw) == .toolActivity(ToolActivity(toolUseID: "t")))
        let missing = #"{"type":"toolActivity","value":{"elapsedSeconds":3}}"#
        guard case .unrecognized = try decode(AgentEvent.self, missing) else { Issue.record("expected unrecognized"); return }
    }

    @Test func conversationOmitsAnEmptyMapAndDecodesAnOlderOrMalformedOne() throws {
        #expect(try !json(Conversation()).contains("toolActivity"))
        let busy = Conversation(toolActivity: ["t": ToolActivity(toolUseID: "t", elapsedSeconds: 30)])
        #expect(try decode(Conversation.self, json(busy)).toolActivity == busy.toolActivity)
        #expect(try decode(Conversation.self, "{}").toolActivity.isEmpty)
        #expect(try decode(Conversation.self, #"{"toolActivity":[1]}"#).toolActivity.isEmpty)
    }

    @Test func activityFoldsBesideTheItemsAndMerges() {
        var conversation = Conversation()
        conversation.apply(use("t"))
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", checkingPermission: true)))
        #expect(conversation.items.count == 1)
        #expect(conversation.toolActivity["t"] == ToolActivity(toolUseID: "t", checkingPermission: true))
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", elapsedSeconds: 30)))
        #expect(conversation.toolActivity["t"] == ToolActivity(toolUseID: "t", elapsedSeconds: 30, checkingPermission: true))
        // The check ending clears only the check.
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", checkingPermission: false)))
        #expect(conversation.toolActivity["t"] == ToolActivity(toolUseID: "t", elapsedSeconds: 30))
        #expect(conversation.items.count == 1)
    }

    @Test func aCheckEndingWithNothingElseLeavesNoEntry() {
        var conversation = Conversation()
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", checkingPermission: true)))
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", checkingPermission: false)))
        #expect(conversation.toolActivity.isEmpty)
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "u")))
        #expect(conversation.toolActivity.isEmpty)
    }

    @Test func theToolsResultClearsItsActivityAndALateHeartbeatIsIgnored() {
        var conversation = Conversation()
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", elapsedSeconds: 30)))
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "u", elapsedSeconds: 60)))
        conversation.apply(.toolResult(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false)))
        #expect(Set(conversation.toolActivity.keys) == ["u"])
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", elapsedSeconds: 90)))
        #expect(Set(conversation.toolActivity.keys) == ["u"])
    }

    @Test(arguments: [
        AgentEvent.turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)),
        .processExited(ProcessExit(status: 1, signaled: false, message: nil)),
        .conversationCleared,
    ])
    func theTurnEndingClearsEveryActivity(_ end: AgentEvent) {
        var conversation = Conversation()
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t", elapsedSeconds: 30)))
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "u", checkingPermission: true)))
        conversation.apply(end)
        #expect(conversation.toolActivity.isEmpty)
    }

    @Test func theMapIsCapped() {
        var conversation = Conversation()
        for index in 0 ..< Conversation.maxToolActivity + 5 {
            conversation.apply(.toolActivity(ToolActivity(toolUseID: "t\(index)", elapsedSeconds: 30)))
        }
        #expect(conversation.toolActivity.count == Conversation.maxToolActivity)
        // A tool already tracked still updates at the cap.
        conversation.apply(.toolActivity(ToolActivity(toolUseID: "t0", elapsedSeconds: 60)))
        #expect(conversation.toolActivity["t0"]?.elapsedSeconds == 60)
    }
}
