import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct TranscriptBuilderTests {
    static func assistant(_ id: String, parent: String? = nil, _ blocks: [ContentBlock]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: blocks))
    }
    static func user(_ id: String, _ text: String, parent: String? = nil) -> ConversationItem {
        .user(UserMessage(id: id, text: text, parentToolUseID: parent))
    }
    static let done = ConversationItem.turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1000, costUSD: nil))

    @Test func flattensPromptsAndBlocksWithStableIDs() {
        let conversation = Conversation(items: [
            Self.user("u1", "hi"),
            Self.assistant("m1", [.thinking("hmm"), .text("hello")]),
            Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u1", "m1#0", "m1#1", "item-2"])
        #expect(rows[1] == .thinking(id: "m1#0", text: "hmm", isStreaming: false))
        #expect(rows[2] == .text(id: "m1#1", text: "hello", isStreaming: false))
    }

    @Test func onlyTheLastBlockOfAnActiveTurnIsStreaming() {
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.thinking("a"), .text("par")])])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows[1] == .thinking(id: "m#0", text: "a", isStreaming: false))
        #expect(rows[2] == .text(id: "m#1", text: "par", isStreaming: true))
    }

    @Test func aRebuiltConversationWithoutTurnResultsIsNotStreaming() {
        // After a daemon restart the transcript has no turn results; only the daemon's status says a turn runs.
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("done")])])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows[1] == .text(id: "m#0", text: "done", isStreaming: false))
    }

    @Test func aTrailingUnrecognizedItemDoesNotEndTheStream() {
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")]), .unrecognized(.string("?"))])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows[1] == .text(id: "m#0", text: "par", isStreaming: true))
    }

    @Test func theDaemonsLastExitEndsAnIdleTranscript() {
        let exit = AgentExit(reason: .daemonRestart, message: "percolatord stopped during this turn", at: .distantPast)
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        #expect(TranscriptBuilder.rows(from: conversation, activity: AgentActivity(lastExit: exit)).last == .agentExit(exit))
        // A running turn has cleared it on the daemon; and a crash already shows its process exit.
        #expect(TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true, lastExit: exit)).last != .agentExit(exit))
        let crashed = Conversation(items: [Self.user("u", "go"), .processExit(ProcessExit(status: 1, signaled: false, message: nil))])
        #expect(TranscriptBuilder.rows(from: crashed, activity: AgentActivity(lastExit: exit)).map(\.id) == ["u", "item-1"])
    }

    @Test func aToolNestedUnderItselfIsExpandedOnce() {
        let task = ToolUse(id: "t1", name: "Task", input: .object([:]))
        let conversation = Conversation(items: [
            Self.assistant("m1", [.toolUse(task)]),
            Self.assistant("m2", parent: "t1", [.toolUse(task)]),
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        guard case let .tool(outer) = rows.first, case let .tool(inner)? = outer.children.first else {
            Issue.record("expected a nested tool"); return
        }
        #expect(inner.children.isEmpty)
    }

    @Test func attachesResultsAndNestsSubagentItemsUnderTheirTool() {
        let task = ToolUse(id: "t1", name: "Task", input: .object(["description": .string("review")]))
        let inner = ToolUse(id: "t2", name: "Read", input: .object(["file_path": .string("/a/b.swift")]))
        var conversation = Conversation(items: [
            Self.user("u", "go"),
            Self.assistant("m1", [.toolUse(task)]),
            Self.assistant("m2", parent: "t1", [.toolUse(inner)]),
            Self.done,
        ])
        conversation.toolResults["t1"] = ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u", "t1", "item-3"])
        guard case let .tool(tool) = rows[1] else { Issue.record("not a tool"); return }
        #expect(tool.result?.content == "ok")
        #expect(tool.children.map(\.id) == ["t2"])
    }

    @Test func anOrphanedSubagentItemStaysTopLevel() {
        let conversation = Conversation(items: [Self.assistant("m", parent: "missing", [.text("x")]), Self.done])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["m#0", "item-1"])
    }

    @Test func unsupportedBlocksAndItemsBecomeNotices() {
        let conversation = Conversation(items: [Self.assistant("m", [.other("redacted_thinking")]), .unrecognized(.string("?")), Self.done])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows[0] == .notice(id: "m#0", .string("Unsupported content: redacted_thinking")))
        #expect(rows[1] == .notice(id: "item-1", .string("?")))
    }

    @Test func itemIDsStayStableWhenOlderItemsArePrepended() {
        var conversation = Conversation(items: [Self.done], baseIndex: 2)
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["item-2"])
        conversation.prepend([Self.user("u0", "a"), Self.done], toolResults: [:])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["u0", "item-1", "item-2"])
    }
}
