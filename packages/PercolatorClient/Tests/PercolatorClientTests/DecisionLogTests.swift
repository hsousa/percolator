import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #941: which mark each answer leaves behind.
@Suite(.timeLimit(.minutes(1))) struct DecisionLogTests {
    @Test func allowAndDenyMarkTheirToolCall() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .allow)
        log.recordTool(toolUseID: "t2", decision: .deny(message: nil))
        #expect(log.tools == ["t1": .allowed, "t2": .denied])
    }

    @Test func questionAnswersAndMissingIDsLeaveNoMark() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .answers([]))
        log.recordTool(toolUseID: nil, decision: .allow)
        #expect(log == DecisionLog())
    }

    @Test func aLaterAnswerForTheSameCallReplacesTheMark() {
        var log = DecisionLog()
        log.recordTool(toolUseID: "t1", decision: .deny(message: nil))
        log.recordTool(toolUseID: "t1", decision: .allow)
        #expect(log.tools["t1"] == .allowed)
    }

    static func call(_ id: String, _ name: String) -> ConversationItem {
        .assistant(AssistantMessage(id: "m-\(id)", parentToolUseID: nil, blocks: [.toolUse(ToolUse(id: id, name: name, input: .null))]))
    }

    static let spawnTool = "mcp__percolator__session_create"
    static let sendTool = "mcp__percolator__session_send"

    @Test func aCallWithAResultIsNotOpen() {
        var conversation = Conversation(items: [Self.call("a", Self.sendTool)])
        conversation.toolResults["a"] = ToolResult(toolUseID: "a", content: "ok", isError: false, truncated: false)
        var log = DecisionLog()
        log.recordHeld(released: true, in: conversation)
        #expect(log == DecisionLog())
    }

    @Test func aHeldAnswerMarksTheOpenSendCall() {
        let conversation = Conversation(items: [Self.call("s", Self.spawnTool), Self.call("m", Self.sendTool)])
        var log = DecisionLog()
        log.recordHeld(released: true, in: conversation)
        #expect(log.tools == ["m": .released])
        log.recordHeld(released: false, in: Conversation(items: [Self.call("n", Self.sendTool)]))
        #expect(log.tools["n"] == .dropped)
    }
}
