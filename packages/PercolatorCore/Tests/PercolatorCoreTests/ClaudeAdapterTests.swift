import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct ClaudeAdapterTests {
    func events(_ outputs: [ClaudeOutput]) -> [AgentEvent] {
        outputs.compactMap {
            switch $0 {
            case let .event(event): event
            case let .permission(request, _): .permissionRequested(request)
            default: nil
            }
        }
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
        #expect(outputs.allSatisfy { if case .unsupportedControlRequest = $0 { false } else { true } })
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

    @Test func streamEventsBecomeMessageStartsBlocksAndDeltasPerThread() {
        var adapter = ClaudeAdapter()
        func stream(_ event: String, parent: String? = nil) -> [ClaudeOutput] {
            let parentJSON = parent.map { #""\#($0)""# } ?? "null"
            return adapter.decode(Data(#"{"type":"stream_event","event":\#(event),"parent_tool_use_id":\#(parentJSON)}"#.utf8))
        }
        let textDelta = #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}"#
        // Nothing to attach a delta to before its message starts.
        #expect(stream(textDelta).isEmpty)

        #expect(stream(#"{"type":"message_start","message":{"id":"msg_1"}}"#) == [.event(.messageStarted(MessageStart(messageID: "msg_1", parentToolUseID: nil)))])
        #expect(stream(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
            == [.event(.blockStarted(BlockStart(messageID: "msg_1", index: 0, block: .text(""))))])
        #expect(stream(textDelta) == [.event(.blockDelta(BlockDelta(messageID: "msg_1", index: 0, kind: .text, text: "Hel")))])
        #expect(stream(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}"#)
            == [.event(.blockDelta(BlockDelta(messageID: "msg_1", index: 0, kind: .text, text: "lo")))])
        #expect(stream(#"{"type":"content_block_delta","index":1,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#)
            == [.event(.blockDelta(BlockDelta(messageID: "msg_1", index: 1, kind: .thinking, text: "hmm")))])
        // Tool input and signature deltas wait for the final block; stops and message deltas carry nothing to show.
        for skipped in [
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"a\""}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"signature_delta","signature":"sig"}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"no index"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
            #"{"type":"message_stop"}"#,
        ] {
            #expect(stream(skipped).isEmpty, "\(skipped)")
        }

        // A subagent's message streams on its own thread without taking over the main one.
        #expect(stream(#"{"type":"message_start","message":{"id":"msg_sub"}}"#, parent: "toolu_p")
            == [.event(.messageStarted(MessageStart(messageID: "msg_sub", parentToolUseID: "toolu_p")))])
        #expect(stream(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"sub"}}"#, parent: "toolu_p")
            == [.event(.blockDelta(BlockDelta(messageID: "msg_sub", index: 0, kind: .text, text: "sub")))])
        #expect(stream(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"!"}}"#)
            == [.event(.blockDelta(BlockDelta(messageID: "msg_1", index: 0, kind: .text, text: "!")))])
    }

    @Test func streamedDeltasFoldIntoTheMessage() {
        var adapter = ClaudeAdapter()
        let lines = [
            #"{"type":"message_start","message":{"id":"msg_1"}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}"#,
        ].map { #"{"type":"stream_event","event":\#($0),"parent_tool_use_id":null}"# }
        let conversation = folded(lines.flatMap { adapter.decode(Data($0.utf8)) })
        #expect(conversation.items == [.assistant(AssistantMessage(id: "msg_1", parentToolUseID: nil, blocks: [.text("Hello")]))])
    }

    @Test func userTextAndToolResultsInOneLineAreBothKept() {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"user","uuid":"u9","parent_tool_use_id":"toolu_p","message":{"role":"user","content":["#
            + #"{"type":"tool_result","tool_use_id":"t1","content":"ok","is_error":false},"#
            + #"{"type":"text","text":"also this"},"#
            + #"{"type":"tool_result","tool_use_id":"t2","content":[{"type":"text","text":"line"},{"type":"image"}],"is_error":true},"#
            + #"{"type":"tool_result","content":"no id"},"#
            + #"{"type":"text","text":"<local-command-stdout>hidden</local-command-stdout>"},"#
            + #"{"type":"text","text":"and that"}]}}"#
        // The text (joined, local-command output dropped) comes first, then each identified result in order.
        #expect(events(adapter.decode(Data(line.utf8))) == [
            .userMessage(UserMessage(id: "u9", text: "also this\nand that", parentToolUseID: "toolu_p")),
            .toolResult(ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)),
            .toolResult(ToolResult(toolUseID: "t2", content: "line\n[image]", isError: true, truncated: false)),
        ])
        // With no text left, only the results remain.
        let resultsOnly = #"{"type":"user","uuid":"u10","message":{"role":"user","content":["#
            + #"{"type":"text","text":"<local-command-caveat>x</local-command-caveat>"},"#
            + #"{"type":"tool_result","tool_use_id":"t3","content":"done"}]}}"#
        #expect(events(adapter.decode(Data(resultsOnly.utf8))) == [.toolResult(ToolResult(toolUseID: "t3", content: "done", isError: false, truncated: false))])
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

    @Test func aRejectedRateLimitEventIsALimit() {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(Data(FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_191_600).utf8))
        #expect(outputs == [.event(.limitReached(AgentLimit(
            kind: .session, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), overageAvailable: false
        )))])
    }

    @Test(arguments: [
        FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: 1_792_191_600),
        #"{"type":"rate_limit_event"}"#,
        #"{"type":"rate_limit_event","rate_limit_info":"rejected"}"#,
        #"{"type":"rate_limit_event","rate_limit_info":{"rateLimitType":"five_hour"}}"#,
    ])
    func anAllowedOrMalformedRateLimitEventIsIgnored(_ line: String) {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(line.utf8)).isEmpty)
    }

    @Test func a429ResultIsALimitThenTheTurnEnd() throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(Data(FakeLine.limitResult(text: "", status: 429).utf8))
        try #require(outputs.count == 2)
        #expect(outputs[0] == .event(.limitReached(AgentLimit(kind: .other))))
        guard case let .event(.turnCompleted(result)) = outputs[1] else { Issue.record("no turn end: \(outputs)"); return }
        #expect(result.isError)
        #expect(result.text == "")
    }

    @Test func aLimitTextResultIsALimitWithItsReset() {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(Data(FakeLine.limitResult(text: "Usage limit reached, resets 1792191600", status: nil).utf8))
        #expect(outputs.first == .event(.limitReached(AgentLimit(kind: .other, resetsAt: Date(timeIntervalSince1970: 1_792_191_600)))))
        #expect(outputs.count == 2)
    }

    @Test func ordinaryAndSuccessfulResultsAreOnlyTheTurnEnd() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(FakeLine.errorResult("Tool failed").utf8)).count == 1)
        #expect(adapter.decode(Data(FakeLine.limitResult(text: "boom", status: 500).utf8)).count == 1)
        // A successful turn that talks about limits isn't one.
        #expect(adapter.decode(Data(FakeLine.result("You've hit your limit").utf8)).count == 1)
        let hostile = String(repeating: "usage limit \u{202E}\u{0000}", count: 200)
        #expect(adapter.decode(Data(FakeLine.limitResult(text: hostile, status: nil).utf8)).count == 1)
    }

    @Test func transcriptSkipsSidechainAndMetaLines() {
        var adapter = ClaudeAdapter(mode: .transcript)
        #expect(adapter.decode(Data(#"{"type":"user","isSidechain":true,"message":{"role":"user","content":"sub"}}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"user","isMeta":true,"message":{"role":"user","content":"caveat"}}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"summary","summary":"x"}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data("not json".utf8)).isEmpty)
    }

    private func userLine(_ content: String, uuid: String = "u1") -> Data {
        Data(#"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":\#(content)}}"#.utf8)
    }

    private func texts(_ outputs: [ClaudeOutput]) -> [String] {
        events(outputs).compactMap { if case let .userMessage(message) = $0 { message.text } else { nil } }
    }

    @Test func transcriptShowsASlashCommandAsItsCommandLine() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let bare = #""<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>""#
        #expect(texts(adapter.decode(userLine(bare))) == ["/model"])
        let withArgs = #""<command-message>snout:issue</command-message>\n<command-name>/snout:issue</command-name>\n<command-args>1535</command-args>""#
        #expect(texts(adapter.decode(userLine(withArgs))) == ["/snout:issue 1535"])
        let indented = #""<command-name>/clear</command-name>\n            <command-message>clear</command-message>\n            <command-args></command-args>""#
        #expect(texts(adapter.decode(userLine(indented))) == ["/clear"])
        let blocks = #"[{"type":"text","text":"<command-name>/review</command-name>\n<command-message>review</command-message>\n<command-args>  12 </command-args>"}]"#
        #expect(texts(adapter.decode(userLine(blocks))) == ["/review 12"])
    }

    @Test func localCommandOutputAndCaveatsAreNotUserMessages() {
        for mode in [ClaudeAdapter.Mode.transcript, .stream] {
            var adapter = ClaudeAdapter(mode: mode)
            for content in [
                #""<local-command-stdout>Set model to `Opus 5.5`</local-command-stdout>""#,
                #""<local-command-stderr>Unknown model</local-command-stderr>""#,
                #""<local-command-stdout></local-command-stdout>""#,
                #""<local-command-caveat>Caveat: The messages below were generated by the user while running local commands.</local-command-caveat>""#,
                #"[{"type":"text","text":"<local-command-stdout>Reconnected.</local-command-stdout>"}]"#,
                #"[{"type":"text","text":"<local-command-caveat>Caveat.</local-command-caveat>"}]"#,
            ] {
                #expect(adapter.decode(userLine(content)).isEmpty, "\(mode): \(content)")
            }
        }
        var stream = ClaudeAdapter(mode: .stream)
        #expect(stream.decode(Data(#"{"type":"system","subtype":"local_command","content":"<local-command-stdout></local-command-stdout>"}"#.utf8)).isEmpty)
    }

    @Test func transcriptShowsAnUnavailableSlashCommandFromItsSystemLine() {
        func system(_ content: String, uuid: String? = "s1") -> Data {
            let id = uuid.map { #""uuid":"\#($0)","# } ?? ""
            return Data(#"{"type":"system","subtype":"local_command",\#(id)"content":"\#(content)"}"#.utf8)
        }
        var transcript = ClaudeAdapter(mode: .transcript)
        let outputs = transcript.decode(system("/plugin"))
        #expect(texts(outputs) == ["/plugin"])
        if case let .userMessage(message)? = events(outputs).first {
            #expect(message.id == "s1" && message.parentToolUseID == nil)
        }
        #expect(texts(transcript.decode(system("/review 12"))) == ["/review 12"])
        #expect(texts(transcript.decode(system("/plugin", uuid: nil))) == ["/plugin"])
        // The daemon already echoed what was typed live.
        var stream = ClaudeAdapter(mode: .stream)
        #expect(stream.decode(system("/plugin")).isEmpty)
        // Output, caveats, plain text, multi-line and absurdly long content are not a typed command.
        for content in [
            "<local-command-stdout>/plugin isn't available in this environment.</local-command-stdout>",
            "<local-command-stderr>Unknown</local-command-stderr>",
            "<local-command-caveat>Caveat.</local-command-caveat>",
            "hello", "/plugin\\nmore", "/" + String(repeating: "a", count: 5000), "",
        ] {
            #expect(transcript.decode(system(content)).isEmpty, "\(content.prefix(40))")
        }
        #expect(transcript.decode(Data(#"{"type":"system","subtype":"turn_duration","content":"/plugin"}"#.utf8)).isEmpty)
    }

    @Test func streamLeavesSlashCommandsToTheDaemonsOwnEcho() {
        // The daemon publishes what the person typed itself, so Claude's record of the command would be a duplicate.
        var adapter = ClaudeAdapter(mode: .stream)
        #expect(adapter.decode(userLine(#""<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>""#)).isEmpty)
    }

    @Test func markupInsideARealPromptIsLeftAlone() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let prompt = #""Fix this: a bubble shows <command-name>/model</command-name> verbatim""#
        #expect(texts(adapter.decode(userLine(prompt))) == ["Fix this: a bubble shows <command-name>/model</command-name> verbatim"])
        let mixed = #"[{"type":"text","text":"<local-command-caveat>Caveat.</local-command-caveat>"},{"type":"text","text":"real words"}]"#
        #expect(texts(adapter.decode(userLine(mixed))) == ["real words"])
    }

    @Test func unknownOutputIsKeptAsUnrecognized() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data("not json".utf8)) == [.event(.unrecognized(.string("not json")))])
        #expect(adapter.decode(Data(#"{"type":"hologram"}"#.utf8)) == [.event(.unrecognized(.object(["type": .string("hologram")])))])
        let compact: JSONValue = .object(["type": .string("system"), "subtype": .string("compact_boundary")])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"compact_boundary"}"#.utf8)) == [.event(.unrecognized(compact))])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"status","status":"requesting"}"#.utf8)).isEmpty)
        for subtype in ["task_started", "task_progress", "task_updated", "task_notification"] {
            #expect(adapter.decode(Data(#"{"type":"system","subtype":"\#(subtype)","task_id":"a1","tool_use_id":"toolu_1"}"#.utf8)).isEmpty)
        }
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"dev_intent","kind":"ios_app","trigger":"project_scan"}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"ui_invalidate","event":"ui.render"}"#.utf8)).isEmpty)
    }

    @Test func controlRequestsOtherThanPermissionsAreFlagged() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(#"{"type":"control_request","request_id":"c1","request":{"subtype":"hook_callback"}}"#.utf8))
            == [.unsupportedControlRequest(id: "c1", subtype: "hook_callback")])
        #expect(adapter.decode(Data(#"{"type":"control_cancel_request","request_id":"r1"}"#.utf8)) == [.controlCancelled(requestID: "r1")])
    }

    @Test func controlRequestWithoutAnIDIsUnrecognizedNotAnEmptyIDRequest() {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"control_request","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{}}}"#
        let output = adapter.decode(Data(line.utf8))
        #expect(output.count == 1)
        guard case .event(.unrecognized) = output[0] else {
            Issue.record("expected an unrecognized event, got \(output)")
            return
        }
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

    // MARK: Per-event size caps

    private func huge(_ count: Int = ClaudeAdapter.maxPayloadStringLength * 20) -> String { String(repeating: "y", count: count) }

    @Test func hugeToolUseInputsAreCappedAndStayValid() {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Write","input":{"content":"\#(huge())","path":"/a"}}]}}"#
        guard case let .event(.assistantBlocks(blocks))? = adapter.decode(Data(line.utf8)).first, case let .toolUse(use) = blocks.blocks[0],
              let content = use.input["content"]?.stringValue else { Issue.record("expected a tool use"); return }
        #expect(content.count < ClaudeAdapter.maxPayloadStringLength + 100)
        #expect(content.contains("truncated"))
        #expect(use.input["path"]?.stringValue == "/a")
        #expect((try? JSONEncoder().encode(use.input)) != nil)
    }

    @Test func aPayloadThatIsBigWithoutBeingLongStringsIsReplacedByAPreview() {
        let many = JSONValue.array((0 ..< 80_000).map { .string("item-\($0)") })
        guard case let .object(capped) = ClaudeAdapter.capped(many) else { Issue.record("expected the preview object"); return }
        #expect(capped["truncated"] == .bool(true))
        #expect(capped["preview"]?.stringValue?.hasPrefix(#"["item-0""#) == true)
        #expect(ClaudeAdapter.capped(.object(["a": .string("small")])) == .object(["a": .string("small")]))
    }

    @Test func unrecognizedPayloadsAreCapped() throws {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"hologram","blob":"\#(huge())"}"#
        guard case let .event(.unrecognized(value))? = adapter.decode(Data(line.utf8)).first else { Issue.record("expected unrecognized"); return }
        #expect(try JSONEncoder().encode(value).count < ClaudeAdapter.maxPayloadStringLength + 200)
        let system = #"{"type":"system","subtype":"weird","blob":"\#(huge())"}"#
        guard case let .event(.unrecognized(other))? = adapter.decode(Data(system.utf8)).first else { Issue.record("expected unrecognized"); return }
        #expect(try JSONEncoder().encode(other).count < ClaudeAdapter.maxPayloadStringLength + 200)
    }

    @Test func permissionInputsAreCappedForClientsButTheOriginalIsKeptForTheAnswer() throws {
        var adapter = ClaudeAdapter()
        let command = huge()
        let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"\#(command)"},"tool_use_id":"t1"}}"#
        guard case let .permission(request, fullInput)? = adapter.decode(Data(line.utf8)).first else { Issue.record("expected a permission"); return }
        #expect((request.input["command"]?.stringValue?.count ?? .max) < ClaudeAdapter.maxPayloadStringLength + 100)
        #expect(fullInput["command"]?.stringValue == command)
        let answer = String(decoding: ClaudeAdapter.permissionResponse(requestID: "r1", decision: .allow, input: fullInput), as: UTF8.self)
        #expect(answer.contains(command))
    }

    @Test func finalBlockCountsAreKeptOnlyForRecentMessages() {
        var adapter = ClaudeAdapter()
        for index in 0 ..< 500 {
            let line = #"{"type":"assistant","message":{"id":"msg_\#(index)","content":[{"type":"text","text":"x"}]},"parent_tool_use_id":null}"#
            _ = adapter.decode(Data(line.utf8))
        }
        #expect(adapter.trackedMessageCount == ClaudeAdapter.finalBlockMemory)

        // A message still streaming its final blocks keeps counting from where it was.
        let next = #"{"type":"assistant","message":{"id":"msg_499","content":[{"type":"text","text":"y"}]},"parent_tool_use_id":null}"#
        guard case let .event(.assistantBlocks(blocks))? = adapter.decode(Data(next.utf8)).first else {
            Issue.record("expected final blocks"); return
        }
        #expect(blocks.startIndex == 1)
    }
}
