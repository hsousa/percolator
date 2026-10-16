import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct ClaudeAdapterTests {
    func events(_ outputs: [ClaudeOutput]) -> [AgentEvent] {
        outputs.compactMap { if case let .event(event) = $0 { event } else { nil } }
    }

    func folded(_ outputs: [ClaudeOutput]) -> Conversation {
        var conversation = Conversation()
        for event in events(outputs) { conversation.apply(event) }
        return conversation
    }

    @Test(arguments: ["text-turn", "tool-approval", "ask-question", "interrupt-then-deny", "thinking-and-tool"])
    func recordedOutputIsFullyUnderstood(_ fixture: String) throws {
        let outputs = try ClaudeFixtures.decode(fixture)
        let unrecognized = events(outputs).filter { if case .unrecognized = $0 { true } else { false } }
        #expect(unrecognized.isEmpty)
        #expect(outputs.allSatisfy { if case .event = $0 { true } else { false } })
    }

    @Test func textTurn() throws {
        let outputs = try ClaudeFixtures.decode("text-turn")
        #expect(events(outputs).first == .sessionStarted(AgentSessionInfo(
            claudeSessionID: "bcaaf952-1190-46ac-8fc4-cd91862b53be", model: "claude-haiku-5-5", cwd: "/work/project",
            permissionMode: "auto", slashCommands: ["compact", "context", "review"], agentVersion: "2.1.296"
        )))
        let conversation = folded(outputs)
        guard conversation.items.count == 2, case let .assistant(message) = conversation.items[0], case let .turnResult(result) = conversation.items[1] else {
            Issue.record("unexpected items \(conversation.items)"); return
        }
        #expect(message.blocks == [.text("Hello from Claude.")])
        #expect(result.subtype == "success")
        #expect(!result.isError)
        #expect(result.text == "Hello from Claude.")
    }

    @Test func toolApprovalRequestAndResult() throws {
        let all = events(try ClaudeFixtures.decode("tool-approval"))
        let input: JSONValue = .object(["command": .string("touch made-by-bash.txt"), "description": .string("Create empty file made-by-bash.txt")])
        #expect(all.contains(.permissionRequested(PermissionRequest(
            id: "46acd3cd-dee4-4103-8808-819ca9466011", toolName: "Bash", toolUseID: "toolu_01QwBCVnuMmsAYc3VxPGLQwT",
            input: input, description: "Create empty file made-by-bash.txt", questions: nil
        ))))
        #expect(all.contains(.toolResult(ToolResult(
            toolUseID: "toolu_01QwBCVnuMmsAYc3VxPGLQwT", content: "(Bash completed with no output)", isError: false, truncated: false
        ))))
    }

    @Test func askUserQuestionCarriesQuestions() throws {
        let request = events(try ClaudeFixtures.decode("ask-question")).compactMap { if case let .permissionRequested(request) = $0 { request } else { nil } }.first
        #expect(request?.toolName == "AskUserQuestion")
        #expect(request?.questions == [UserQuestion(
            question: "Tea or coffee?", header: "Drink",
            options: [QuestionOption(label: "Tea", description: "Pick tea"), QuestionOption(label: "Coffee", description: "Pick coffee")],
            multiSelect: false
        )])
    }

    @Test func interruptedTurnThenDeniedTool() throws {
        let all = events(try ClaudeFixtures.decode("interrupt-then-deny"))
        #expect(all.filter { if case .sessionStarted = $0 { true } else { false } }.count == 2)
        #expect(all.contains { if case let .userMessage(message) = $0 { message.text == "[Request interrupted by user]" } else { false } })
        let results = all.compactMap { if case let .turnCompleted(result) = $0 { result } else { nil } }
        #expect(results.map(\.subtype) == ["error_during_execution", "success"])
        #expect(results.map(\.isError) == [true, false])
        #expect(all.contains(.toolResult(ToolResult(toolUseID: "toolu_01CXCk2Yj5V3WVkkVdGzz3km", content: "User denied", isError: true, truncated: false))))
    }

    @Test func blocksSentOnePerLineLandAtTheirIndex() throws {
        let conversation = folded(try ClaudeFixtures.decode("thinking-and-tool"))
        guard case let .assistant(first) = conversation.items.first else { Issue.record("expected assistant"); return }
        #expect(first.id == "msg_011Cg6XkBVaZGvxezBcfnKsL")
        #expect(first.blocks.count == 2)
        guard first.blocks.count == 2, case .thinking = first.blocks[0], case let .toolUse(tool) = first.blocks[1] else {
            Issue.record("unexpected blocks \(first.blocks)"); return
        }
        #expect(tool.name == "ToolSearch")
    }

    @Test func transcriptRebuildsTheThread() throws {
        let conversation = folded(try ClaudeFixtures.decode("transcript-interrupt-then-deny", mode: .transcript))
        let userTexts = conversation.items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
        #expect(userTexts == [
            "Write a 400-word story about a lighthouse.",
            "[Request interrupted by user]",
            "Run: touch denied.txt with Bash, then say what happened in 5 words.",
            "What file did I ask you to touch earlier? 5 words.",
        ])
        let assistants = conversation.items.compactMap { if case let .assistant(message) = $0 { message } else { nil } }
        #expect(assistants.map(\.blocks.count) == [2, 1, 1])
        #expect(assistants.last?.blocks == [.text("`denied.txt`, in the working directory.")])
        #expect(conversation.toolResults["toolu_01HH3xAmd55WXe7B56iWZuiV"]?.isError == true)
    }

    @Test func transcriptSkipsSidechainAndMetaLines() {
        var adapter = ClaudeAdapter(mode: .transcript)
        #expect(adapter.decode(Data(#"{"type":"user","isSidechain":true,"message":{"role":"user","content":"sub"}}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"user","isMeta":true,"message":{"role":"user","content":"caveat"}}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"summary","summary":"x"}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data("not json".utf8)).isEmpty)
    }

    @Test func unknownOutputIsKeptAsUnrecognized() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data("not json".utf8)) == [.event(.unrecognized(.string("not json")))])
        #expect(adapter.decode(Data(#"{"type":"hologram"}"#.utf8)) == [.event(.unrecognized(.object(["type": .string("hologram")])))])
        let compact: JSONValue = .object(["type": .string("system"), "subtype": .string("compact_boundary")])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"compact_boundary"}"#.utf8)) == [.event(.unrecognized(compact))])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"status","status":"requesting"}"#.utf8)).isEmpty)
    }

    @Test func controlRequestsOtherThanPermissionsAreFlagged() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(#"{"type":"control_request","request_id":"c1","request":{"subtype":"hook_callback"}}"#.utf8))
            == [.unsupportedControlRequest(id: "c1", subtype: "hook_callback")])
        #expect(adapter.decode(Data(#"{"type":"control_cancel_request","request_id":"r1"}"#.utf8)) == [.controlCancelled(requestID: "r1")])
    }

    @Test func longToolResultsAreTruncated() {
        var adapter = ClaudeAdapter()
        let long = String(repeating: "x", count: ToolResult.maxContentLength + 10)
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"\#(long)"},{"type":"image"}]}]}}"#
        guard case let .event(.toolResult(result))? = adapter.decode(Data(line.utf8)).first else { Issue.record("expected tool result"); return }
        #expect(result.truncated)
        #expect(result.content.count == ToolResult.maxContentLength)
    }

    @Test func outgoingMessagesAreSingleNDJSONLines() {
        func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
        #expect(text(ClaudeAdapter.userMessage("hi")) == #"{"message":{"content":"hi","role":"user"},"type":"user"}"# + "\n")
        #expect(text(ClaudeAdapter.interrupt(requestID: "i1")) == #"{"request":{"subtype":"interrupt"},"request_id":"i1","type":"control_request"}"# + "\n")
        let input: JSONValue = .object(["command": .string("ls")])
        #expect(text(ClaudeAdapter.permissionResponse(requestID: "r1", decision: .allow, input: input))
            == #"{"response":{"request_id":"r1","response":{"behavior":"allow","updatedInput":{"command":"ls"}},"subtype":"success"},"type":"control_response"}"# + "\n")
        #expect(text(ClaudeAdapter.permissionResponse(requestID: "r1", decision: .deny(message: nil), input: input))
            == #"{"response":{"request_id":"r1","response":{"behavior":"deny","message":"The user denied this request"},"subtype":"success"},"type":"control_response"}"# + "\n")
        #expect(text(ClaudeAdapter.permissionResponse(requestID: "r2", decision: .answer(["Tea or coffee?": "Tea"]), input: .object(["questions": .array([])])))
            == #"{"response":{"request_id":"r2","response":{"behavior":"allow","updatedInput":{"answers":{"Tea or coffee?":"Tea"},"questions":[]}},"subtype":"success"},"type":"control_response"}"# + "\n")
        #expect(text(ClaudeAdapter.controlError(requestID: "c1", message: "Unsupported"))
            == #"{"response":{"error":"Unsupported","request_id":"c1","subtype":"error"},"type":"control_response"}"# + "\n")
    }
}
