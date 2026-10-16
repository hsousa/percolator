import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct ConversationTests {
    func folded(_ events: [AgentEvent]) -> Conversation {
        var conversation = Conversation()
        for event in events { conversation.apply(event) }
        return conversation
    }

    @Test func streamedTextIsReplacedByFinalBlocks() {
        var conversation = folded([
            .messageStarted(MessageStart(messageID: "m1", parentToolUseID: nil)),
            .blockStarted(BlockStart(messageID: "m1", index: 0, block: .text(""))),
            .blockDelta(BlockDelta(messageID: "m1", index: 0, kind: .text, text: "Hel")),
            .blockDelta(BlockDelta(messageID: "m1", index: 0, kind: .text, text: "lo")),
        ])
        #expect(conversation.items == [.assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [.text("Hello")]))])

        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 0, blocks: [.text("Hello.")])))
        #expect(conversation.items == [.assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [.text("Hello.")]))])
    }

    @Test func finalBlocksArriveOnePerLineAtTheirIndex() {
        let tool = ToolUse(id: "t1", name: "Bash", input: .object(["command": .string("ls")]))
        let conversation = folded([
            .messageStarted(MessageStart(messageID: "m1", parentToolUseID: nil)),
            .blockStarted(BlockStart(messageID: "m1", index: 0, block: .thinking(""))),
            .blockDelta(BlockDelta(messageID: "m1", index: 0, kind: .thinking, text: "plan")),
            .assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 0, blocks: [.thinking("plan")])),
            .blockStarted(BlockStart(messageID: "m1", index: 1, block: .toolUse(ToolUse(id: "t1", name: "Bash", input: .object([:]))))),
            .assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 1, blocks: [.toolUse(tool)])),
        ])
        #expect(conversation.items == [.assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [.thinking("plan"), .toolUse(tool)]))])
    }

    @Test func finalBlocksWithoutStreamingCreateTheMessage() {
        let conversation = folded([
            .userMessage(UserMessage(id: "u1", text: "go", parentToolUseID: nil)),
            .assistantBlocks(AssistantBlocks(messageID: "m9", parentToolUseID: "t0", startIndex: 0, blocks: [.text("sub")])),
        ])
        #expect(conversation.items == [
            .user(UserMessage(id: "u1", text: "go", parentToolUseID: nil)),
            .assistant(AssistantMessage(id: "m9", parentToolUseID: "t0", blocks: [.text("sub")])),
        ])
    }

    @Test func toolResultsAreKeyedByToolUse() {
        let result = ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)
        #expect(folded([.toolResult(result)]).toolResults == ["t1": result])
    }

    @Test func permissionRequestsArePendingUntilResolvedOrTheTurnEnds() {
        let first = PermissionRequest(id: "r1", toolName: "Bash", toolUseID: "t1", input: .object([:]), description: nil, questions: nil)
        let second = PermissionRequest(id: "r2", toolName: "Edit", toolUseID: "t2", input: .object([:]), description: nil, questions: nil)
        var conversation = folded([.permissionRequested(first), .permissionRequested(second), .permissionRequested(first)])
        #expect(conversation.pendingRequests.map(\.id) == ["r2", "r1"])

        conversation.apply(.permissionResolved(PermissionResolution(requestID: "r2", outcome: .allowed)))
        #expect(conversation.pendingRequests.map(\.id) == ["r1"])

        let result = TurnResult(isError: true, subtype: "error_during_execution", text: nil, durationMs: nil, costUSD: nil)
        conversation.apply(.turnCompleted(result))
        #expect(conversation.pendingRequests.isEmpty)
        #expect(conversation.items.last == .turnResult(result))
    }

    @Test func processExitClearsPendingRequests() {
        let request = PermissionRequest(id: "r1", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)
        let exit = ProcessExit(status: 1, signaled: false, message: "crashed")
        let conversation = folded([.permissionRequested(request), .processExited(exit)])
        #expect(conversation.pendingRequests.isEmpty)
        #expect(conversation.items == [.processExit(exit)])
    }

    @Test func sessionInfoIsReplacedOnEachStart() {
        let first = AgentSessionInfo(claudeSessionID: "a", model: "haiku", cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        let second = AgentSessionInfo(claudeSessionID: "a", model: "opus", cwd: nil, permissionMode: nil, slashCommands: ["compact"], agentVersion: nil)
        #expect(folded([.sessionStarted(first), .sessionStarted(second)]).info == second)
    }

    @Test func roundTripsAndToleratesUnknownItems() throws {
        let conversation = folded([
            .userMessage(UserMessage(id: "u1", text: "go", parentToolUseID: nil)),
            .assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 0, blocks: [.text("ok")])),
            .unrecognized(.string("?")),
        ])
        let data = try PercolatorJSON.encoder().encode(conversation)
        #expect(try PercolatorJSON.decoder().decode(Conversation.self, from: data) == conversation)

        let item = try PercolatorJSON.decoder().decode(ConversationItem.self, from: Data(#"{"type":"poll","value":1}"#.utf8))
        #expect(item == .unrecognized(.object(["type": .string("poll"), "value": .number(1)])))
    }
}
