import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ConversationTests {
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

    @Test func assistantBlocksSetSentAtOnceFromTheFirstThatHasOne() {
        let first = Date(timeIntervalSince1970: 1_800_000_000), later = first.addingTimeInterval(5)
        var conversation = Conversation()
        conversation.apply(.messageStarted(MessageStart(messageID: "m", parentToolUseID: nil)))
        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [.text("a")])))
        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 1, blocks: [.text("b")], sentAt: first)))
        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 2, blocks: [.text("c")], sentAt: later)))
        guard case let .assistant(message) = conversation.items.last else { Issue.record("no assistant item"); return }
        #expect(message.sentAt == first)
        #expect(message.blocks.count == 3)
    }

    @Test func assistantBlocksWithoutSentAtLeaveItNil() {
        let conversation = folded([
            .assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [.text("a")])),
        ])
        guard case let .assistant(message) = conversation.items.last else { Issue.record("no assistant item"); return }
        #expect(message.sentAt == nil)
    }

    @Test func conversationDecodesAnAssistantItemWithoutSentAt() throws {
        let json = #"{"items":[{"type":"assistant","value":{"id":"m","blocks":[]}}]}"#
        let conversation = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(json.utf8))
        guard case let .assistant(message) = conversation.items.last else { Issue.record("no assistant item"); return }
        #expect(message.sentAt == nil)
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
        let first = AgentSessionInfo(conversationID: "a", model: "haiku", cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        let second = AgentSessionInfo(conversationID: "a", model: "opus", cwd: nil, permissionMode: nil, slashCommands: ["compact"], agentVersion: nil)
        #expect(folded([.sessionStarted(first), .sessionStarted(second)]).info == second)
    }

    /// A rebuilt conversation's info (from the transcript) has an effort; a live `system/init` doesn't carry one.
    @Test func aStartWithoutEffortKeepsThePreviousEffort() {
        let rebuilt = AgentSessionInfo(
            conversationID: "a", model: "haiku", cwd: "/w", permissionMode: "auto", slashCommands: [], agentVersion: nil, effort: "high"
        )
        let live = AgentSessionInfo(conversationID: "a", model: "opus", cwd: "/w", permissionMode: "default", slashCommands: ["compact"], agentVersion: "2")
        let conversation = folded([.sessionStarted(rebuilt), .sessionStarted(live)])
        var expected = live
        expected.effort = "high"
        #expect(conversation.info == expected)
    }

    @Test func aStartWithAnEffortReplacesThePreviousEffort() {
        let first = AgentSessionInfo(conversationID: "a", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil, effort: "high")
        let second = AgentSessionInfo(conversationID: "a", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil, effort: "low")
        #expect(folded([.sessionStarted(first), .sessionStarted(second)]).info?.effort == "low")
        #expect(folded([.sessionStarted(second)]).info?.effort == "low")
    }

    @Test func infoWithEffortRoundTrips() throws {
        let info = AgentSessionInfo(conversationID: "a", model: "haiku", cwd: nil, permissionMode: "auto", slashCommands: [], agentVersion: nil, effort: "medium")
        let conversation = folded([.sessionStarted(info), .userMessage(UserMessage(id: "u1", text: "go", parentToolUseID: nil))])
        let data = try PercolatorJSON.encoder().encode(conversation)
        #expect(String(decoding: data, as: UTF8.self).contains(#""effort":"medium""#))
        #expect(try PercolatorJSON.decoder().decode(Conversation.self, from: data) == conversation)
    }

    @Test func olderInfoWithoutEffortDecodes() throws {
        let json = #"{"conversationID":"a","model":"haiku","permissionMode":"auto","slashCommands":[]}"#
        let info = try PercolatorJSON.decoder().decode(AgentSessionInfo.self, from: Data(json.utf8))
        #expect(info == AgentSessionInfo(conversationID: "a", model: "haiku", cwd: nil, permissionMode: "auto", slashCommands: [], agentVersion: nil))
        #expect(info.effort == nil)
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

    @Test(.timeLimit(.minutes(1)))
    func longStreamsAppendInPlace() {
        var conversation = Conversation()
        conversation.apply(.messageStarted(MessageStart(messageID: "m", parentToolUseID: nil)))
        conversation.apply(.blockStarted(BlockStart(messageID: "m", index: 0, block: .text(""))))
        conversation.apply(.blockStarted(BlockStart(messageID: "m", index: 1, block: .thinking(""))))
        let chunk = String(repeating: "a", count: 100)
        let elapsed = ContinuousClock().measure {
            for _ in 0 ..< 200_000 {
                conversation.apply(.blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: chunk)))
            }
        }
        conversation.apply(.blockDelta(BlockDelta(messageID: "m", index: 1, kind: .thinking, text: "hm")))
        conversation.apply(.blockDelta(BlockDelta(messageID: "m", index: 1, kind: .unknown, text: "ignored")))
        guard case let .assistant(message) = conversation.items.first, case let .text(text) = message.blocks[0] else {
            Issue.record("expected streamed text"); return
        }
        #expect(text.utf8.count == 20_000_000)
        #expect(message.blocks[1] == .thinking("hm"))
        // Copying the text per delta is quadratic (1.8 s for 40k deltas in a debug build here, so ~45 s for these 200k);
        // appending in place stays well under a second.
        #expect(elapsed < TestTiming.prompt)
    }

    @Test func conversationClearedEmptiesEverythingAndKeepsNothing() {
        var conversation = folded([
            .sessionStarted(AgentSessionInfo(conversationID: "c", model: "m", cwd: nil, permissionMode: nil, slashCommands: ["compact"], agentVersion: nil, effort: "high")),
            .userMessage(UserMessage(id: "u", text: "hi", parentToolUseID: nil)),
            .toolResult(ToolResult(toolUseID: "t1", content: "out", isError: false, truncated: false)),
            .permissionRequested(PermissionRequest(id: "r", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)),
            .taskUpdated(AgentTask(id: "b1", kind: .command, title: "Sleep", startedAt: Date(timeIntervalSince1970: 1))),
        ])
        conversation.baseIndex = 7
        conversation.apply(.conversationCleared)
        #expect(conversation == Conversation())
        #expect(conversation.baseIndex == 0)
        #expect(conversation.info == nil)
        // The fold keeps working afterwards.
        conversation.apply(.userMessage(UserMessage(id: "u2", text: "again", parentToolUseID: nil)))
        #expect(conversation.items.count == 1)
    }
}
