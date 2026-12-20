import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ClaudeAdapterTests {
    func events(_ outputs: [ProviderOutput]) -> [AgentEvent] {
        outputs.compactMap {
            switch $0 {
            case let .event(event): event
            case let .permission(request, _): .permissionRequested(request)
            default: nil
            }
        }
    }

    func folded(_ outputs: [ProviderOutput]) -> Conversation {
        var conversation = Conversation()
        for event in events(outputs) { conversation.apply(event) }
        return conversation
    }

    @Test(arguments: ["text-turn", "tool-approval", "ask-question", "interrupt-then-deny", "thinking-and-tool", "background-tasks", "background-tasks-stop", "ask-question-preview", "monitor-wakes", "background-timeout"])
    func recordedOutputIsFullyUnderstood(_ fixture: String) throws {
        let outputs = try ClaudeFixtures.decode(fixture)
        let unrecognized = events(outputs).filter { if case .unrecognized = $0 { true } else { false } }
        #expect(unrecognized.isEmpty)
        #expect(outputs.allSatisfy { if case .unsupportedControlRequest = $0 { false } else { true } })
    }

    @Test func textTurn() throws {
        let outputs = try ClaudeFixtures.decode("text-turn")
        #expect(events(outputs).first == .sessionStarted(AgentSessionInfo(
            conversationID: "bcaaf952-1190-46ac-8fc4-cd91862b53be", model: "claude-haiku-5-5", cwd: "/work/project",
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

    /// Claude's `stop_task` control request, recorded in `background-tasks-stop` (`--stop-task`): the CLI answers our request id
    /// with a success `control_response`, and the task then reports `killed`.
    @Test func recordedStopTaskRequestIsAnsweredAndKillsTheTask() throws {
        let lines = try ClaudeFixtures.lines("background-tasks-stop").compactMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let reply = lines.first { $0["type"]?.stringValue == "control_response" && $0["response"]?["request_id"]?.stringValue == "recorder-stop-task" }
        #expect(reply?["response"]?["subtype"]?.stringValue == "success")
        let killed = lines.first { $0["subtype"]?.stringValue == "task_updated" && $0["patch"]?["status"]?.stringValue == "killed" }
        #expect(killed?["task_id"]?.stringValue != nil)
    }

    /// The adapter turns the recorded `killed` update into a task signal; the empty success `control_response` is only a
    /// control answer (no conversation event), which `ControlChannel` ignores for an id it never opened.
    @Test func recordedStopTaskUpdateIsATaskSignalAndItsEmptyReplyIsIgnored() throws {
        let outputs = try ClaudeFixtures.decode("background-tasks-stop")
        let killed = outputs.compactMap { if case let .task(signal) = $0, signal.kind == .updated, signal.status == "killed" { signal } else { nil } }
        #expect(killed.count == 1)
        #expect(killed.first?.taskID == "bebou3ooz")
        var adapter = ClaudeAdapter()
        let reply = Data(#"{"type":"control_response","response":{"subtype":"success","request_id":"recorder-stop-task","response":{}}}"#.utf8)
        #expect(adapter.decode(reply) == [.controlResponse(requestID: "recorder-stop-task", result: .success(.object([:])))])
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
        func stream(_ event: String, parent: String? = nil) -> [ProviderOutput] {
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
            .toolResult(ToolResult(toolUseID: "t2", content: "line\n[image not shown]", isError: true, truncated: false)),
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

    /// #1465: once a Claude process holds an entry in `errors`, it flags every later result `is_error`, even a turn that
    /// completed normally. Such a turn is a success.
    @Test func aCompletedTurnFlaggedIsErrorIsASuccess() throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(Data(FakeLine.completedFlaggedResult("The lanes are still running.").utf8))
        try #require(outputs.count == 1)
        guard case let .event(.turnCompleted(result)) = outputs[0] else { Issue.record("no turn end: \(outputs)"); return }
        #expect(!result.isError)
        #expect(result.subtype == "success")
        #expect(result.text == "The lanes are still running.")
    }

    @Test(arguments: [
        FakeLine.completedFlaggedResult("API Error: 404", terminal: "api_error", stop: "stop_sequence"),
        FakeLine.completedFlaggedResult("boom", terminal: "aborted_streaming"),
        FakeLine.completedFlaggedResult("boom", stop: "stop_sequence"),
        FakeLine.errorResult("Tool failed"),
        FakeLine.limitResult(text: "boom", status: 500),
    ])
    func aFlaggedTurnThatDidNotCompleteNormallyStaysAnError(_ line: String) throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(Data(line.utf8))
        guard case let .event(.turnCompleted(result)) = outputs.last else { Issue.record("no turn end: \(outputs)"); return }
        #expect(result.isError)
    }

    /// A turn a rejected `rate_limit_event` refused stays a limited error, whatever shape its result has.
    @Test func aCompletedFlaggedTurnARateLimitRefusedStaysALimit() throws {
        var adapter = ClaudeAdapter()
        _ = adapter.decode(Data(FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_191_600).utf8))
        let outputs = adapter.decode(Data(FakeLine.completedFlaggedResult("Stopped.").utf8))
        guard case let .event(.turnCompleted(result)) = outputs.last else { Issue.record("no turn end: \(outputs)"); return }
        #expect(result.isError)
        #expect(result.hitLimit == true)
    }

    /// #814: a refused model is reported, and its turn stays an error, whatever shape the result has.
    @Test func aCompletedFlaggedTurnWithARefusedModelStaysAnError() throws {
        var adapter = ClaudeAdapter()
        let refusal = #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"x"}]},"error":"model_not_found"}"#
        _ = adapter.decode(Data(refusal.utf8))
        let outputs = adapter.decode(Data(FakeLine.completedFlaggedResult("x").utf8))
        #expect(outputs.contains(.modelUnavailable))
        guard case let .event(.turnCompleted(result)) = outputs.last else { Issue.record("no turn end: \(outputs)"); return }
        #expect(result.isError)
    }

    /// The public log keeps only an `errors` entry's leading tag: the rest can quote tool output or paths.
    @Test func errorKindsKeepOnlyTheLeadingTag() {
        let entries: [JSONValue] = [
            .string("[ede_diagnostic] result_type=user /Users/me/secret"), .string("failed reading /Users/me/secret"),
            .string("[" + String(repeating: "a", count: 50) + "] x"), .string("[open"), .number(3),
        ]
        #expect(ClaudeAdapter.errorKinds(entries) == ["[ede_diagnostic]", "untagged", "untagged", "untagged", "untagged"])
    }

    @Test func aCompletedFlaggedLimitTextIsStillALimit() throws {
        var adapter = ClaudeAdapter()
        let line = FakeLine.completedFlaggedResult("Usage limit reached, resets 1792191600")
        let outputs = adapter.decode(Data(line.utf8))
        #expect(outputs.first == .event(.limitReached(AgentLimit(kind: .other, resetsAt: Date(timeIntervalSince1970: 1_792_191_600)))))
        guard case let .event(.turnCompleted(result)) = outputs.last else { Issue.record("no turn end: \(outputs)"); return }
        #expect(result.isError)
        #expect(result.hitLimit == true)
    }

    // MARK: Message timestamps

    private func timestamped(_ type: String, _ stamp: String?, body: String) -> Data {
        let field = stamp.map { #","timestamp":"\#($0)""# } ?? ""
        return Data(#"{"type":"\#(type)","uuid":"u1"\#(field),\#(body)}"#.utf8)
    }

    private func sentAts(_ outputs: [ProviderOutput]) -> [Date?] {
        events(outputs).compactMap {
            switch $0 {
            case let .userMessage(message): .some(message.sentAt)
            case let .assistantBlocks(blocks): .some(blocks.sentAt)
            default: nil
            }
        }
    }

    @Test(arguments: [ClaudeAdapter.Mode.stream, .transcript])
    func aUserLinesTimestampBecomesItsSentAt(_ mode: ClaudeAdapter.Mode) throws {
        let body = #""message":{"role":"user","content":"hi"}"#
        var adapter = ClaudeAdapter(mode: mode)
        let fractional = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z"))
        #expect(sentAts(adapter.decode(timestamped("user", "2026-10-19T13:38:02.226Z", body: body))) == [fractional])
        let whole = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02Z"))
        #expect(whole == Date(timeIntervalSince1970: 1_792_417_082))
        #expect(sentAts(adapter.decode(timestamped("user", "2026-10-19T13:38:02Z", body: body))) == [whole])
        #expect(sentAts(adapter.decode(timestamped("user", nil, body: body))) == [nil])
        #expect(sentAts(adapter.decode(timestamped("user", "yesterday", body: body))) == [nil])
        // A non-string timestamp is as good as none.
        #expect(sentAts(adapter.decode(Data(#"{"type":"user","uuid":"u1","timestamp":12,"message":{"role":"user","content":"hi"}}"#.utf8))) == [nil])
    }

    @Test(arguments: [ClaudeAdapter.Mode.stream, .transcript])
    func anAssistantLinesTimestampBecomesItsBlocksSentAt(_ mode: ClaudeAdapter.Mode) throws {
        let body = #""message":{"id":"msg_1","role":"assistant","content":[{"type":"text","text":"a"}]}"#
        var adapter = ClaudeAdapter(mode: mode)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:04.500Z"))
        #expect(sentAts(adapter.decode(timestamped("assistant", "2026-10-19T13:38:04.500Z", body: body))) == [stamp])
        let next = #""message":{"id":"msg_2","role":"assistant","content":[{"type":"text","text":"b"}]}"#
        #expect(sentAts(adapter.decode(timestamped("assistant", nil, body: next))) == [nil])
        let third = #""message":{"id":"msg_3","role":"assistant","content":[{"type":"text","text":"c"}]}"#
        #expect(sentAts(adapter.decode(timestamped("assistant", "yesterday", body: third))) == [nil])
    }

    @Test(arguments: [ClaudeAdapter.Mode.stream, .transcript])
    func aUserLineWithTextAndToolResultsStampsItsMessage(_ mode: ClaudeAdapter.Mode) throws {
        var adapter = ClaudeAdapter(mode: mode)
        let line = timestamped("user", "2026-10-19T13:38:02.226Z", body:
            #""message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"},{"type":"text","text":"also"}]}"#)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z"))
        let decoded = events(adapter.decode(line))
        #expect(decoded.count == 2)
        guard case let .userMessage(message)? = decoded.first else { Issue.record("no user message in \(decoded)"); return }
        #expect(message.text == "also" && message.sentAt == stamp)
    }

    @Test func aTranscriptSlashCommandSystemLineIsStampedAndOthersAreNot() throws {
        var transcript = ClaudeAdapter(mode: .transcript)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z"))
        let body = #""subtype":"local_command","content":"/plugin""#
        #expect(sentAts(transcript.decode(timestamped("system", "2026-10-19T13:38:02.226Z", body: body))) == [stamp])
        #expect(sentAts(transcript.decode(timestamped("system", nil, body: body))) == [nil])
        #expect(sentAts(transcript.decode(timestamped("system", "yesterday", body: body))) == [nil])
    }

    @Test func decodeTranscriptLineStillReturnsTheTimestampAndStampsTheMessage() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z"))
        let line = timestamped("user", "2026-10-19T13:38:02.226Z", body: #""message":{"role":"user","content":"hi"}"#)
        let decoded = adapter.decodeTranscriptLine(line)
        #expect(decoded.timestamp == stamp)
        #expect(sentAts(decoded.outputs) == [stamp])
        #expect(adapter.decodeTranscriptLine(timestamped("user", "yesterday", body: #""message":{"role":"user","content":"hi"}"#)).timestamp == nil)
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

    private func texts(_ outputs: [ProviderOutput]) -> [String] {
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

    /// Claude's `tool_progress` heartbeat (#586), as Claude Code 2.1 streams it every 30 s while a tool runs.
    static let heartbeat = #"{"type":"tool_progress","heartbeat":true,"elapsed_time_seconds":120,"tool_name":"Bash","tool_use_id":"toolu_01ABC-heartbeat-3","parent_tool_use_id":"toolu_01ABC","session_id":"s","uuid":"u1"}"#
    static let checking = #"{"type":"system","subtype":"permission_check_status","status":"checking","tool_use_id":"toolu_01ABC","session_id":"s","uuid":"u2"}"#
    static let checked = #"{"type":"system","subtype":"permission_check_status","status":"done","tool_use_id":"toolu_01ABC","session_id":"s","uuid":"u3"}"#

    @Test func heartbeatsAndPermissionChecksBecomeToolActivityKeyedByTheRunningTool() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(Self.checking.utf8)) == [.event(.toolActivity(ToolActivity(toolUseID: "toolu_01ABC", checkingPermission: true)))])
        #expect(adapter.decode(Data(Self.checked.utf8)) == [.event(.toolActivity(ToolActivity(toolUseID: "toolu_01ABC", checkingPermission: false)))])
        #expect(adapter.decode(Data(Self.heartbeat.utf8)) == [.event(.toolActivity(ToolActivity(toolUseID: "toolu_01ABC", elapsedSeconds: 120)))])
    }

    @Test func otherToolProgressShapesAreNeverUnrecognized() {
        var adapter = ClaudeAdapter()
        // Not a heartbeat, keyed by its own id, fractional seconds floored.
        #expect(adapter.decode(Data(#"{"type":"tool_progress","elapsed_time_seconds":45.7,"tool_use_id":"toolu_2"}"#.utf8))
            == [.event(.toolActivity(ToolActivity(toolUseID: "toolu_2", elapsedSeconds: 45)))])
        let dropped = [
            #"{"type":"tool_progress","heartbeat":true,"elapsed_time_seconds":30}"#,
            #"{"type":"tool_progress","heartbeat":true,"tool_use_id":"toolu_3-heartbeat-1"}"#,
            #"{"type":"tool_progress","parent_tool_use_id":"toolu_4"}"#,
            #"{"type":"tool_progress","parent_tool_use_id":"toolu_4","elapsed_time_seconds":-5}"#,
            #"{"type":"tool_progress","parent_tool_use_id":"toolu_4","elapsed_time_seconds":"soon"}"#,
            #"{"type":"system","subtype":"permission_check_status","status":"checking"}"#,
            #"{"type":"system","subtype":"permission_check_status","status":"pondering","tool_use_id":"toolu_5"}"#,
        ]
        for line in dropped { #expect(adapter.decode(Data(line.utf8)).isEmpty, "\(line)") }
        // An absurd elapsed time is clamped, never a trap.
        #expect(adapter.decode(Data(#"{"type":"tool_progress","parent_tool_use_id":"t","elapsed_time_seconds":1e300}"#.utf8))
            == [.event(.toolActivity(ToolActivity(toolUseID: "t", elapsedSeconds: ClaudeAdapter.maxElapsedSeconds)))])
    }

    @Test func aTranscriptDropsHeartbeatsAndPermissionChecks() {
        var adapter = ClaudeAdapter(mode: .transcript)
        for line in [Self.heartbeat, Self.checking, Self.checked] { #expect(adapter.decode(Data(line.utf8)).isEmpty) }
    }

    @Test func unknownOutputIsKeptAsUnrecognized() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data("not json".utf8)) == [.event(.unrecognized(.string("not json")))])
        #expect(adapter.decode(Data(#"{"type":"hologram"}"#.utf8)) == [.event(.unrecognized(.object(["type": .string("hologram")])))])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"status","status":"requesting"}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"task_started","tool_use_id":"toolu_1"}"#.utf8))
            == [.event(.unrecognized(.object(["type": .string("system"), "subtype": .string("task_started"), "tool_use_id": .string("toolu_1")])))])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"dev_intent","kind":"ios_app","trigger":"project_scan"}"#.utf8)).isEmpty)
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"ui_invalidate","event":"ui.render"}"#.utf8)).isEmpty)
        // #657: git state is live via `Session.git`; the line adds nothing to the conversation.
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"vcs_state_changed","kind":"rebase","cwd":"/w","session_id":"s"}"#.utf8)).isEmpty)
        // #674: Claude Code retrying an API call; the final failure arrives as a `result` error.
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"api_retry","attempt":6,"error":"unknown","error_status":null,"max_retries":10,"retry_delay_ms":19545,"session_id":"s"}"#.utf8)).isEmpty)
    }

    /// #854: Claude Code titling its own session. Percolator names sessions itself (`SessionNamer`), so the title is dropped,
    /// live and on history replay.
    @Test func sessionTitleChangedIsDropped() {
        let line = Data(#"{"type":"system","subtype":"session_title_changed","title":"Review Agent View Visuals (#718)","session_id":"s","uuid":"u"}"#.utf8)
        var stream = ClaudeAdapter()
        #expect(stream.decode(line).isEmpty)
        var transcript = ClaudeAdapter(mode: .transcript)
        #expect(transcript.decode(line).isEmpty)
    }

    /// #1298: Claude Code pushing a change shows as an info notice with the pull request's number and link, not as
    /// an unrecognized output.
    @Test func codeChangePublishedIsAnInfoNotice() {
        let line = Data(#"{"type":"system","subtype":"code_change_published","action":"pushed","identifier":"17","provider":"github","repo":"o/r","url":"https://github.com/o/r/pull/17","session_id":"s","uuid":"u"}"#.utf8)
        var adapter = ClaudeAdapter()
        let notices = adapter.decode(line).compactMap { output -> AgentNotice? in
            if case let .event(.notice(notice)) = output { notice } else { nil }
        }
        #expect(notices.count == 1)
        #expect(notices.first?.level == .info)
        #expect(notices.first?.text == "Pull request #17 pushed\nhttps://github.com/o/r/pull/17")
    }

    func signals(_ outputs: [ProviderOutput]) -> [TaskSignal] {
        outputs.compactMap { if case let .task(signal) = $0 { signal } else { nil } }
    }

    @Test func everyTaskEventOfTheRecordingBecomesASignal() throws {
        let outputs = try ClaudeFixtures.decode("background-tasks")
        let all = signals(outputs)
        #expect(all.map(\.kind) == [.started, .progress, .progress, .updated, .notification, .started, .output, .started, .output, .updated, .notification, .started, .updated, .notification, .notification])
        #expect(all.map(\.taskID) == [
            "a7d717aa447d6a18b", "a7d717aa447d6a18b", "a7d717aa447d6a18b", "a7d717aa447d6a18b", "a7d717aa447d6a18b",
            "by3trpjd1", "by3trpjd1", "bdntr7z3a", "bdntr7z3a", "bdntr7z3a", "bdntr7z3a",
            "b0wtu1uem", "by3trpjd1", "by3trpjd1", "b0wtu1uem",
        ])
        let live = outputs.compactMap { if case let .liveTasks(list) = $0 { list.map(\.taskID) } else { nil } }
        #expect(live == [["by3trpjd1"], ["by3trpjd1", "bdntr7z3a"], ["by3trpjd1"], []])
    }

    @Test func aSubagentStartCarriesItsTypePromptAndToolCall() throws {
        let started = try #require(signals(try ClaudeFixtures.decode("background-tasks")).first)
        #expect(started.runID == "0mvnwq1zb-5e26906d")
        #expect(started.toolUseID == "toolu_01CfrREK9kTRjnfwg27Rs7Kq")
        #expect(started.title == "List current directory files")
        #expect(started.taskType == "local_agent")
        #expect(started.isBackgrounded == false)
        #expect(started.subagentType == "general-purpose")
        #expect(started.prompt == "List the files in the current working directory (use ls -la) and report them briefly.")
    }

    @Test func progressUpdateAndNotificationCarryTheirFields() throws {
        let all = signals(try ClaudeFixtures.decode("background-tasks"))
        #expect(all[2].tokens == 21263 && all[2].toolUses == 2 && all[2].durationMs == 4754 && all[2].lastTool == "SubagentHandback")
        #expect(all[3].status == "completed")
        #expect(all[3].endedAt == Date(timeIntervalSince1970: 1_792_937_553.348))
        #expect(all[4].status == "completed")
        #expect(all[4].outputFile?.hasSuffix("/tasks/a7d717aa447d6a18b.output") == true)
        #expect(all[10].status == "stopped")
        #expect(all[9].status == "killed")
        // A foreground command gets a notification too (no update), with an empty output file.
        #expect(all[11].isBackgrounded == false)
        #expect(all[14].status == "completed")
    }

    /// `monitor-wakes` (`--idle`): after the person's turn, each Monitor event wakes the idle agent for a turn of its own
    /// (`init` … `result` with `origin.kind` "task-notification"), and so does the monitor's end (#484).
    @Test func aTurnABackgroundTaskWokeIsMarkedRightBeforeItsResult() throws {
        let outputs = try ClaudeFixtures.decode("monitor-wakes")
        let marks = outputs.indices.filter { outputs[$0] == .taskNotificationTurn }
        let results = outputs.indices.filter { if case .event(.turnCompleted) = outputs[$0] { true } else { false } }
        try #require(results.count == 5)
        // The person's own turn (the first) carries no mark; every woken one does, just before its result.
        #expect(marks == results.dropFirst().map { $0 - 1 })
        // The last woke after the monitor's terminal notification.
        let notification = try #require(outputs.lastIndex { if case let .task(signal) = $0 { signal.kind == .notification } else { false } })
        #expect(notification > results[3] && notification < results[4])
    }

    @Test func aResultOfAnotherOriginIsNotMarked() {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"result","subtype":"success","is_error":false,"result":"x","origin":{"kind":"something-else"}}"#
        #expect(!adapter.decode(Data(line.utf8)).contains(.taskNotificationTurn))
    }

    @Test func aBackgroundCommandsToolResultNamesItsOutputFile() throws {
        let outputs = signals(try ClaudeFixtures.decode("background-tasks")).filter { $0.kind == .output }
        #expect(outputs.map(\.taskID) == ["by3trpjd1", "bdntr7z3a"])
        #expect(outputs[0].toolUseID == "toolu_01W92NEq2n76Uq4Emwsk1qCW")
        #expect(outputs[0].outputFile?.hasSuffix("/tasks/by3trpjd1.output") == true)
        #expect(outputs[1].outputFile?.hasSuffix("/tasks/bdntr7z3a.output") == true)
    }

    /// #616: a foreground command past its Bash timeout: started `is_backgrounded:false`, then a `task_updated` patch
    /// saying it is backgrounded, then the result naming its output file.
    @Test func aCommandMovedToTheBackgroundOnItsTimeoutSaysSoInItsPatchAndResult() throws {
        let all = signals(try ClaudeFixtures.decode("background-timeout"))
        let id = try #require(all.first { $0.kind == .started }?.taskID)
        #expect(all.first { $0.kind == .started }?.isBackgrounded == false)
        #expect(all.contains { $0.kind == .updated && $0.taskID == id && $0.isBackgrounded == true })
        let output = try #require(all.first { $0.kind == .output })
        #expect(output.taskID == id)
        #expect(output.outputFile?.hasSuffix("/tasks/\(id).output") == true)
        // A patch without the field says nothing about it.
        #expect(all.filter { $0.kind == .updated && $0.status != nil }.allSatisfy { $0.isBackgrounded == nil })
    }

    @Test func taskLinesMissingFieldsStillDecodeAndTheRestIsNil() {
        var adapter = ClaudeAdapter()
        let started = adapter.decode(Data(#"{"type":"system","subtype":"task_started","task_id":"a1"}"#.utf8))
        #expect(started == [.task(TaskSignal(kind: .started, taskID: "a1"))])
        let updated = adapter.decode(Data(#"{"type":"system","subtype":"task_updated","task_id":"a1","run_id":"r"}"#.utf8))
        #expect(updated == [.task(TaskSignal(kind: .updated, taskID: "a1", runID: "r"))])
        // An unknown task type passes through raw; `TaskBook` decides what it means.
        let odd = adapter.decode(Data(#"{"type":"system","subtype":"task_started","task_id":"a2","task_type":"remote_thing","description":"x"}"#.utf8))
        #expect(odd == [.task(TaskSignal(kind: .started, taskID: "a2", title: "x", taskType: "remote_thing"))])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"background_tasks_changed"}"#.utf8)) == [.liveTasks([])])
        #expect(adapter.decode(Data(#"{"type":"system","subtype":"background_tasks_changed","tasks":[{"run_id":"r"},{"task_id":"a1"}]}"#.utf8))
            == [.liveTasks([LiveTask(taskID: "a1", runID: nil)])])
    }

    @Test func aTaskLineWithoutAUsableIDIsUnrecognized() {
        var adapter = ClaudeAdapter()
        for line in [
            #"{"type":"system","subtype":"task_progress"}"#,
            #"{"type":"system","subtype":"task_updated","task_id":""}"#,
            #"{"type":"system","subtype":"task_notification","task_id":7}"#,
        ] {
            let out = adapter.decode(Data(line.utf8))
            #expect(out.count == 1)
            #expect(signals(out).isEmpty)
            if case .event(.unrecognized) = out.first {} else { Issue.record("expected unrecognized for \(line)") }
        }
        // Malformed field types are dropped, not fatal.
        let odd = adapter.decode(Data(#"{"type":"system","subtype":"task_progress","task_id":"a","usage":{"total_tokens":"many","tool_uses":1.5},"patch":{"end_time":"soon","status":3}}"#.utf8))
        #expect(odd == [.task(TaskSignal(kind: .progress, taskID: "a"))])
    }

    @Test func anUnknownStatusPassesThroughRaw() {
        var adapter = ClaudeAdapter()
        let out = adapter.decode(Data(#"{"type":"system","subtype":"task_notification","task_id":"a","status":"exploded"}"#.utf8))
        #expect(out == [.task(TaskSignal(kind: .notification, taskID: "a", status: "exploded"))])
    }

    @Test func hostileAndHugeStringsDecodeWithoutTrouble() {
        var adapter = ClaudeAdapter()
        let huge = String(repeating: "x\\u202E", count: 200_000)
        let line = #"{"type":"system","subtype":"task_started","task_id":"a","description":""# + huge + #"","prompt":""# + huge + #""}"#
        let out = signals(adapter.decode(Data(line.utf8)))
        #expect(out.count == 1)
        #expect(out.first?.title?.count == 400_000)
    }

    @Test func parallelSubagentsKeepTheirOwnSignals() {
        var adapter = ClaudeAdapter()
        let lines = [
            #"{"type":"system","subtype":"task_started","task_id":"a","description":"A","task_type":"local_agent"}"#,
            #"{"type":"system","subtype":"task_started","task_id":"b","description":"B","task_type":"local_agent"}"#,
            #"{"type":"system","subtype":"task_progress","task_id":"b","usage":{"total_tokens":5}}"#,
            #"{"type":"system","subtype":"task_progress","task_id":"a","usage":{"total_tokens":9}}"#,
        ]
        let all = lines.flatMap { signals(adapter.decode(Data($0.utf8))) }
        #expect(all.map(\.taskID) == ["a", "b", "b", "a"])
        #expect(all.map(\.tokens) == [nil, nil, 5, 9])
        #expect(all.map(\.title) == ["A", "B", nil, nil])
    }

    @Test func aBashResultNamingABackgroundTaskMarksItBackgroundInStreamModeOnly() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Command running in background with ID: b1. Output is being written to: /tmp/x/tasks/b1.output. You will be notified.","is_error":false}]},"tool_use_result":{"backgroundTaskId":"b1"}}"#
        var stream = ClaudeAdapter()
        let started = signals(stream.decode(Data(line.utf8)))
        #expect(started.map(\.outputFile) == ["/tmp/x/tasks/b1.output"])
        #expect(started.map(\.isBackgrounded) == [true])
        #expect(started.map(\.toolUseID) == ["toolu_1"])
        var transcript = ClaudeAdapter(mode: .transcript)
        #expect(signals(transcript.decode(Data(line.utf8))).isEmpty)
        let noPath = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"started","is_error":false}]},"tool_use_result":{"backgroundTaskId":"b1"}}"#
        #expect(signals(stream.decode(Data(noPath.utf8))) == [TaskSignal(kind: .output, taskID: "b1", isBackgrounded: true)])
        let noTask = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Output is being written to: /tmp/x/tasks/b1.output. ok","is_error":false}]}}"#
        #expect(signals(stream.decode(Data(noTask.utf8))).isEmpty)
        let emptyID = #"{"type":"user","message":{"role":"user","content":[]},"tool_use_result":{"backgroundTaskId":""}}"#
        #expect(signals(stream.decode(Data(emptyID.utf8))).isEmpty)
    }

    /// #616: the tool result of a foreground Bash that Claude Code moved to the background on its timeout (shape from a real
    /// 2.1.316 transcript; its `task_started` said `is_backgrounded: false`).
    @Test func aForegroundBashMovedToTheBackgroundOnItsTimeoutIsMarkedBackground() {
        var adapter = ClaudeAdapter()
        let output = signals(adapter.decode(Data(FakeLine.movedToBackground(toolUseID: "toolu_1", taskID: "b1", outputFile: "/tmp/x/tasks/b1.output").utf8)))
        #expect(output == [TaskSignal(kind: .output, taskID: "b1", toolUseID: "toolu_1", isBackgrounded: true, outputFile: "/tmp/x/tasks/b1.output")])
    }

    @Test func theStopRequestIsAControlRequestForTheTask() {
        let line = String(decoding: ClaudeAdapter.stopTask(requestID: "r1", taskID: "b1"), as: UTF8.self)
        #expect(line == #"{"request":{"subtype":"stop_task","task_id":"b1"},"request_id":"r1","type":"control_request"}"# + "\n")
    }

    @Test func controlRequestsOtherThanPermissionsAreFlagged() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(#"{"type":"control_request","request_id":"c1","request":{"subtype":"hook_callback"}}"#.utf8))
            == [.unsupportedControlRequest(id: "c1", subtype: "hook_callback")])
        #expect(adapter.decode(Data(#"{"type":"control_cancel_request","request_id":"r1"}"#.utf8)) == [.controlCancelled(requestID: "r1")])
    }

    @Test func controlRequestWithoutAnIDIsUnrecognizedNotAnEmptyIDRequest() throws {
        var adapter = ClaudeAdapter()
        let line = #"{"type":"control_request","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{}}}"#
        let output = adapter.decode(Data(line.utf8))
        try #require(output.count == 1)
        guard case .event(.unrecognized) = output[0] else {
            Issue.record("expected an unrecognized event, got \(output)")
            return
        }
    }

    /// #868: the head and the tail are kept, the middle's size said.
    @Test func longToolResultsKeepHeadAndTail() {
        var adapter = ClaudeAdapter()
        let half = ToolResult.maxContentLength / 2
        let long = String(repeating: "h", count: half) + String(repeating: "m", count: 10) + String(repeating: "t", count: half)
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"\#(long)"},{"type":"image"}]}]}}"#
        guard case let .event(.toolResult(result))? = adapter.decode(Data(line.utf8)).first else { Issue.record("expected tool result"); return }
        #expect(result.truncated)
        // The skipped picture's note ("\n[image not shown]", 18 bytes) ends the text, so the kept tail starts 18 earlier.
        #expect(result.omittedBytes == 28)
        #expect(result.content.hasPrefix(String(repeating: "h", count: half)))
        #expect(result.content.hasSuffix("ttt\n[image not shown]"))
        #expect(!result.content.contains("mm"))
    }

    @Test func outgoingMessagesAreSingleNDJSONLines() {
        func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
        #expect(text(ClaudeAdapter.userMessage(TurnRequest(text: "hi", settings: nil, requestID: "r"))) == #"{"message":{"content":"hi","role":"user"},"type":"user"}"# + "\n")
        #expect(text(ClaudeAdapter.interrupt(requestID: "i1")) == #"{"request":{"subtype":"interrupt"},"request_id":"i1","type":"control_request"}"# + "\n")
        let input: JSONValue = .object(["command": .string("ls")])
        #expect(text(ClaudeAdapter.permissionResponse(requestID: "r1", decision: .allow, input: input))
            == #"{"response":{"request_id":"r1","response":{"behavior":"allow","updatedInput":{"command":"ls"}},"subtype":"success"},"type":"control_response"}"# + "\n")
        #expect(text(ClaudeAdapter.permissionResponse(requestID: "r1", decision: .deny(message: nil), input: input))
            == #"{"response":{"request_id":"r1","response":{"behavior":"deny","message":"The user denied this request"},"subtype":"success"},"type":"control_response"}"# + "\n")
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

    // MARK: Informational notices

    private func informational(_ extra: String, isSidechain: Bool = false) -> Data {
        Data((#"{"parentUuid":"p0","isSidechain":\#(isSidechain),"type":"system","subtype":"informational","isMeta":false,"#
            + #""timestamp":"2026-10-24T20:54:59.953Z","uuid":"df9e26fc""# + extra + "}").utf8)
    }

    private func notices(_ outputs: [ProviderOutput]) -> [AgentNotice] {
        events(outputs).compactMap { if case let .notice(notice) = $0 { notice } else { nil } }
    }

    @Test func aStreamWarningLineIsANoticeWithItsIDLevelTextAndTime() throws {
        var adapter = ClaudeAdapter()
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-24T20:54:59.953Z"))
        let outputs = adapter.decode(informational(#","content":"Unknown command: /celar. Did you mean /clear?","level":"warning""#))
        #expect(outputs == [.event(.notice(AgentNotice(
            id: "df9e26fc", level: .warning, text: "Unknown command: /celar. Did you mean /clear?", sentAt: stamp
        )))])
    }

    @Test(arguments: [#","level":"notice""#, "", #","level":"shout""#, #","level":7"#])
    func anInformationalLineWithoutAWarningOrErrorLevelIsInfo(_ level: String) {
        var adapter = ClaudeAdapter()
        let found = notices(adapter.decode(informational(#","content":"line one\nline two""# + level)))
        #expect(found.map(\.level) == [.info])
        #expect(found.map(\.text) == ["line one\nline two"])
    }

    @Test func anErrorLevelInformationalLineIsAnError() {
        var adapter = ClaudeAdapter()
        #expect(notices(adapter.decode(informational(#","content":"bad","level":"error""#))).map(\.level) == [.error])
    }

    @Test(arguments: ["", #","content":"""#, #","content":"  \n ""#, #","content":42"#, #","content":null"#])
    func anInformationalLineWithNothingToShowStaysUnrecognized(_ content: String) {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(informational(content + #","level":"warning""#))
        #expect(outputs.count == 1)
        guard case let .event(.unrecognized(value))? = outputs.first else { Issue.record("expected unrecognized, got \(outputs)"); return }
        #expect(value["subtype"] == .string("informational"))
    }

    @Test func aTranscriptInformationalLineIsANoticeAndASidechainOneIsSkipped() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-24T20:54:59.953Z"))
        #expect(adapter.decode(informational(#","content":"Heads up","level":"warning""#))
            == [.event(.notice(AgentNotice(id: "df9e26fc", level: .warning, text: "Heads up", sentAt: stamp)))])
        #expect(adapter.decode(informational(#","content":"Heads up","level":"warning""#, isSidechain: true)).isEmpty)
        // Nothing to show is skipped, as other bookkeeping lines are.
        #expect(adapter.decode(informational(#","content":"""#)).isEmpty)
    }

    @Test func aRebuiltTranscriptKeepsTheNoticeBetweenItsMessages() {
        let lines = [
            #"{"type":"user","uuid":"u1","sessionId":"s","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"system","subtype":"informational","isSidechain":false,"uuid":"n1","level":"warning","content":"Unknown command: /celar"}"#,
            #"{"type":"assistant","uuid":"a1","message":{"id":"msg_1","role":"assistant","model":"claude-x","content":[{"type":"text","text":"Hi"}]}}"#,
        ]
        var adapter = ClaudeAdapter(mode: .transcript)
        var conversation = Conversation()
        for line in lines {
            for case let .event(event) in adapter.decode(Data(line.utf8)) { conversation.apply(event) }
        }
        let kinds = conversation.items.map { item -> String in
            switch item {
            case let .user(message): "user:\(message.text)"
            case .assistant: "assistant"
            case let .notice(notice): "notice:\(notice.level.rawValue):\(notice.text)"
            default: "other"
            }
        }
        #expect(kinds == ["user:hi", "notice:warning:Unknown command: /celar", "assistant"])
    }

    @Test(arguments: [ClaudeAdapter.Mode.stream, .transcript])
    func anOversizedInformationalLineIsCapped(_ mode: ClaudeAdapter.Mode) {
        var adapter = ClaudeAdapter(mode: mode)
        let text = huge()
        let found = notices(adapter.decode(informational(#","content":"\#(text)""#)))
        #expect(found.count == 1)
        let capped = found.first?.text ?? ""
        #expect(capped.hasPrefix(String(text.prefix(ClaudeAdapter.maxPayloadStringLength))))
        #expect(capped.count < ClaudeAdapter.maxPayloadStringLength + 100)
        #expect(capped.hasSuffix("[truncated \(text.count - ClaudeAdapter.maxPayloadStringLength) characters]"))
    }

    // MARK: Task notifications and injected context (transcript user lines Claude Code wrote itself)

    static let notificationXML = #"<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n<output-file>/tmp/tasks/b1.output</output-file>\n<status>completed</status>\n<summary>Background command \"npm test\" completed (exit code 0)</summary>\n</task-notification>"#
    static let notificationText = #"Background task completed: Background command "npm test" completed (exit code 0)"#

    private func notificationLine(_ content: String, origin: String? = #"{"kind":"task-notification","producer":"session-task","runId":"r1"}"#) -> Data {
        let originField = origin.map { #","origin":\#($0)"# } ?? ""
        return Data((#"{"type":"user","uuid":"n1","timestamp":"2026-10-24T20:54:59.953Z","isMeta":false"# + originField
            + #","message":{"role":"user","content":\#(content)}}"#).utf8)
    }

    @Test func aTranscriptTaskNotificationLineIsANoticeNotAPrompt() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-10-24T20:54:59.953Z"))
        #expect(adapter.decode(notificationLine("\"\(Self.notificationXML)\""))
            == [.event(.notice(AgentNotice(id: "n1", level: .info, text: Self.notificationText, sentAt: stamp)))])
    }

    @Test func aTaskNotificationInATextBlockIsANotice() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let outputs = adapter.decode(notificationLine(#"[{"type":"text","text":"\#(Self.notificationXML)"}]"#))
        #expect(texts(outputs).isEmpty)
        #expect(notices(outputs).map(\.text) == [Self.notificationText])
        #expect(notices(outputs).map(\.id) == ["n1"])
    }

    @Test(arguments: [nil, #"{"kind":"task-notification"}"#])
    func aTaskNotificationWithoutTheFullOriginIsStillANotice(_ origin: String?) {
        var adapter = ClaudeAdapter(mode: .transcript)
        let outputs = adapter.decode(notificationLine("\"\(Self.notificationXML)\"", origin: origin))
        #expect(texts(outputs).isEmpty)
        #expect(notices(outputs).map(\.text) == [Self.notificationText])
    }

    @Test func aTaskNotificationWithoutSummaryOrStatusSaysWhatItHas() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let noSummary = #""<task-notification>\n<task-id>b1</task-id>\n<status>failed</status>\n</task-notification>""#
        #expect(notices(adapter.decode(notificationLine(noSummary))).map(\.text) == ["Background task failed"])
        let bare = #""<task-notification>\n<task-id>b1</task-id>\n</task-notification>""#
        #expect(notices(adapter.decode(notificationLine(bare))).map(\.text) == ["Background task notification"])
        // The origin alone marks the line, whatever its text.
        #expect(notices(adapter.decode(notificationLine(#""done""#))).map(\.text) == ["Background task notification"])
        #expect(notices(adapter.decode(notificationLine(#""<task-notification>\n<status>  </status>\n</task-notification>""#))).map(\.text)
            == ["Background task notification"])
    }

    @Test func aPromptMentioningTheTagStaysAPrompt() {
        var adapter = ClaudeAdapter(mode: .transcript)
        for prompt in [
            "Why does <task-notification> show up?",
            "<task-notification>\\n<status>completed</status>\\n</task-notification> shows as a bubble",
            "see: <task-notification><status>completed</status></task-notification>",
            "<system-reminder>a</system-reminder> real words <system-reminder>b</system-reminder>",
            "<system-reminder>quoted</system-reminder> then my question",
        ] {
            let outputs = adapter.decode(notificationLine("\"\(prompt)\"", origin: nil))
            #expect(texts(outputs).count == 1, "\(prompt)")
            #expect(notices(outputs).isEmpty, "\(prompt)")
        }
    }

    @Test func liveUserLinesWithTheMarkupAreUnchanged() {
        var adapter = ClaudeAdapter(mode: .stream)
        #expect(texts(adapter.decode(notificationLine("\"\(Self.notificationXML)\"", origin: nil))).count == 1)
        #expect(notices(adapter.decode(notificationLine("\"\(Self.notificationXML)\""))).isEmpty)
        #expect(notices(adapter.decode(userLine(#""<system-reminder>x</system-reminder>""#))).isEmpty)
    }

    @Test func aNotificationAfterAToolResultKeepsItsPlace() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let content = #"[{"type":"tool_result","tool_use_id":"t1","content":"ok"},{"type":"text","text":"\#(Self.notificationXML)"}]"#
        let kinds = events(adapter.decode(notificationLine(content, origin: nil))).map { event -> String in
            switch event {
            case let .toolResult(result): "result:\(result.toolUseID)"
            case let .notice(notice): "notice:\(notice.text)"
            case let .userMessage(message): "user:\(message.text)"
            default: "other"
            }
        }
        #expect(kinds == ["result:t1", "notice:\(Self.notificationText)"])
    }

    @Test func anInjectedSystemReminderIsAGenericNotice() {
        var adapter = ClaudeAdapter(mode: .transcript)
        for content in [
            #""<system-reminder>\nThe user opened a file.\n</system-reminder>""#,
            #""  <system-reminder>x</system-reminder>\n""#,
            #"[{"type":"text","text":"<system-reminder>x</system-reminder>"}]"#,
        ] {
            let outputs = adapter.decode(userLine(content))
            #expect(texts(outputs).isEmpty, "\(content)")
            #expect(notices(outputs).map(\.text) == ["Injected context"], "\(content)")
            #expect(notices(outputs).map(\.level) == [.info], "\(content)")
        }
        // An unknown tag is not on the list: it stays the prompt it might be.
        #expect(texts(adapter.decode(userLine(#""<my-note>x</my-note>""#))) == ["<my-note>x</my-note>"])
    }

    // MARK: Compaction (#232)

    private func usages(_ outputs: [ProviderOutput]) -> [Int] {
        outputs.compactMap { if case let .contextUsage(used) = $0 { used } else { nil } }
    }

    @Test func aRecordedCompactIsOneNoticeWithItsTokensAndNoSummaryPrompt() throws {
        let lines = try ClaudeFixtures.lines("compact-manual")
        var adapter = ClaudeAdapter(mode: .stream)
        let outputs = lines.flatMap { adapter.decode($0) }
        let boundary = try #require(lines.compactMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            .first { $0["subtype"]?.stringValue == "compact_boundary" })
        #expect(notices(outputs) == [AgentNotice(
            id: boundary["uuid"]?.stringValue, level: .info, text: "Conversation compacted · 27k → 8.1k tokens"
        )])
        #expect(texts(outputs).isEmpty, "the summary Claude Code sends itself isn't a prompt")
        #expect(usages(outputs).last == 8066, "the context gauge drops to what is left after compacting")
        #expect(!events(outputs).contains { if case .unrecognized = $0 { true } else { false } })
    }

    private func boundary(_ metadata: String, key: String = "compact_metadata", extra: String = "") -> Data {
        Data(#"{"type":"system","subtype":"compact_boundary","uuid":"b1"\#(extra),"\#(key)":\#(metadata)}"#.utf8)
    }

    @Test func anAutoCompactSaysSo() {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(boundary(#"{"trigger":"auto","pre_tokens":190000,"post_tokens":1500}"#))
        #expect(notices(outputs).map(\.text) == ["Conversation auto-compacted · 190k → 1.5k tokens"])
        #expect(usages(outputs) == [1500])
    }

    @Test(arguments: [#"null"#, #"{}"#, #"{"trigger":7,"pre_tokens":"x"}"#, #"{"trigger":"manual","pre_tokens":100}"#, #"[1]"#,
                      #"{"pre_tokens":-1,"post_tokens":5}"#, #"{"pre_tokens":9,"post_tokens":-5}"#])
    func aBoundaryWithoutBothTokenCountsIsJustTheLabel(_ metadata: String) {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(boundary(metadata))
        #expect(notices(outputs).map(\.text) == ["Conversation compacted"], "\(metadata)")
        #expect(usages(outputs).isEmpty, "\(metadata)")
    }

    @Test func aSubagentsCompactIsNotTheConversations() {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(boundary(#"{"trigger":"auto","pre_tokens":9,"post_tokens":1}"#, extra: #","parent_tool_use_id":"toolu_1""#))
        #expect(outputs.isEmpty)
    }

    // MARK: Injected lines (#598)

    @Test func aSyntheticOrMetaStreamLineIsNeverAPrompt() {
        var adapter = ClaudeAdapter()
        let synthetic = Data(#"{"type":"user","uuid":"s1","isSynthetic":true,"message":{"role":"user","content":"summary"}}"#.utf8)
        #expect(adapter.decode(synthetic).isEmpty, "no boundary before it")
        _ = adapter.decode(boundary(#"{"trigger":"manual"}"#))
        #expect(adapter.decode(synthetic).isEmpty, "right after a boundary")
        #expect(texts(adapter.decode(userLine(#""typed""#))) == ["typed"], "a line without the flags stays a prompt")
        let meta = Data(#"{"type":"user","uuid":"m1","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"skill"}]}}"#.utf8)
        #expect(adapter.decode(meta).isEmpty)
        let subagent = Data(#"{"type":"user","uuid":"s2","isSynthetic":true,"parent_tool_use_id":"toolu_p","message":{"role":"user","content":[{"type":"text","text":"skill"}]}}"#.utf8)
        #expect(adapter.decode(subagent).isEmpty, "a subagent's injection too")
        let unflagged = Data(#"{"type":"user","uuid":"s3","isSynthetic":false,"isMeta":false,"message":{"role":"user","content":"typed"}}"#.utf8)
        #expect(texts(adapter.decode(unflagged)) == ["typed"], "false flags are no injection")
    }

    @Test func anInjectedLineKeepsItsToolResults() {
        var adapter = ClaudeAdapter()
        let line = Data(#"{"type":"user","uuid":"s1","isSynthetic":true,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"ok"},{"type":"text","text":"skill"}]}}"#.utf8)
        let outputs = events(adapter.decode(line))
        #expect(outputs.count == 1)
        guard case let .toolResult(result) = outputs.first else { Issue.record("no tool result: \(outputs)"); return }
        #expect(result.toolUseID == "toolu_1")
        #expect(result.content == "ok")
    }

    private func skillToolUses(_ outputs: [ProviderOutput]) -> [String] {
        events(outputs).flatMap { event -> [String] in
            guard case let .assistantBlocks(blocks) = event else { return [] }
            return blocks.blocks.compactMap { if case let .toolUse(use) = $0, use.name == "Skill" { use.id } else { nil } }
        }
    }

    private func resultTexts(_ outputs: [ProviderOutput]) -> [String] {
        events(outputs).compactMap { if case let .toolResult(result) = $0 { result.content } else { nil } }
    }

    @Test func aRecordedSkillCallShowsNoInjectedPromptLive() throws {
        var adapter = ClaudeAdapter(mode: .stream)
        let outputs = try ClaudeFixtures.lines("skill-tool").flatMap { adapter.decode($0) }
        #expect(texts(outputs).isEmpty, "the skill's instructions aren't a prompt")
        #expect(skillToolUses(outputs).count == 1)
        #expect(resultTexts(outputs) == ["Launching skill: fixture-skill"])
        #expect(!events(outputs).contains { if case .unrecognized = $0 { true } else { false } })
    }

    @Test func aRebuiltSkillCallShowsOnlyThePersonsPrompt() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        let outputs = try ClaudeFixtures.lines("transcript-skill-tool").flatMap { adapter.decode($0) }
        #expect(texts(outputs) == ["Use the Skill tool to run the fixture-skill skill."])
        #expect(skillToolUses(outputs).count == 1)
        #expect(resultTexts(outputs) == ["Launching skill: fixture-skill"])
    }

    @Test func aRecordedSkillSlashCommandShowsNoInjectedPrompt() throws {
        var live = ClaudeAdapter(mode: .stream)
        let liveOutputs = try ClaudeFixtures.lines("skill-slash").flatMap { live.decode($0) }
        #expect(texts(liveOutputs).isEmpty, "live, the daemon already echoed what was typed")
        #expect(!events(liveOutputs).contains { if case .unrecognized = $0 { true } else { false } })
        var rebuilt = ClaudeAdapter(mode: .transcript)
        #expect(texts(try ClaudeFixtures.lines("transcript-skill-slash").flatMap { rebuilt.decode($0) }) == ["/fixture-skill"])
    }

    @Test func aTranscriptCompactIsANoticeAndItsSummaryIsNoPrompt() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        let stamp = try #require(ClaudeAdapter.timestamp("2026-11-10T14:03:00.095Z"))
        let line = boundary(
            #"{"trigger":"manual","preTokens":27839,"postTokens":11479}"#, key: "compactMetadata",
            extra: #","isSidechain":false,"content":"Conversation compacted","level":"info","timestamp":"2026-11-10T14:03:00.095Z""#
        )
        #expect(notices(adapter.decode(line)) == [AgentNotice(id: "b1", level: .info, text: "Conversation compacted · 28k → 11k tokens", sentAt: stamp)])
        let summary = Data(#"{"type":"user","uuid":"s1","isCompactSummary":true,"isVisibleInTranscriptOnly":true,"message":{"role":"user","content":"This session is being continued"}}"#.utf8)
        #expect(adapter.decode(summary).isEmpty)
        let sidechain = boundary(#"{"trigger":"auto","preTokens":9,"postTokens":1}"#, key: "compactMetadata", extra: #","isSidechain":true"#)
        #expect(adapter.decode(sidechain).isEmpty)
    }

    // MARK: Compacting status (#910)

    private static let compactStart = Date(timeIntervalSince1970: 1_700_000_000)

    private func compactionEvents(_ outputs: [ProviderOutput]) -> [CompactionActivity] {
        events(outputs).compactMap { if case let .compaction(activity) = $0 { activity } else { nil } }
    }

    private func status(_ body: String) -> Data {
        Data(#"{"type":"system","subtype":"status",\#(body),"session_id":"s","uuid":"u"}"#.utf8)
    }

    @Test func aRecordedCompactShowsTheCompactingStateFromItsStatusToItsEnd() throws {
        let lines = try ClaudeFixtures.lines("compact-manual")
        var adapter = ClaudeAdapter(mode: .stream)
        adapter.now = { Self.compactStart }
        let outputs = lines.flatMap { adapter.decode($0) }
        #expect(compactionEvents(outputs) == [CompactionActivity(active: true, startedAt: Self.compactStart), CompactionActivity(active: false)])
        // The row ends before the "Conversation compacted · 27k → 8.1k tokens" notice it makes way for.
        let kinds = events(outputs).compactMap { event -> String? in
            switch event {
            case .compaction(let activity): activity.active ? "start" : "end"
            case .notice: "notice"
            default: nil
            }
        }
        #expect(kinds == ["start", "end", "notice"])
        #expect(!events(outputs).contains { if case .unrecognized = $0 { true } else { false } })
        #expect(folded(outputs).compaction == nil)
    }

    @Test func otherStatusesStaySilent() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(status(#""status":"requesting""#)).isEmpty)
        #expect(adapter.decode(status(#""status":null"#)).isEmpty)
    }

    @Test func aFailedCompactionEndsTheState() {
        var adapter = ClaudeAdapter()
        adapter.now = { Self.compactStart }
        #expect(compactionEvents(adapter.decode(status(#""status":"compacting""#))) == [CompactionActivity(active: true, startedAt: Self.compactStart)])
        #expect(compactionEvents(adapter.decode(status(#""status":null,"compact_result":"failed""#))) == [CompactionActivity(active: false)])
        // A second end has nothing to end.
        #expect(compactionEvents(adapter.decode(status(#""status":null,"compact_result":"failed""#))).isEmpty)
    }

    @Test func aBoundaryWithoutAnEndStatusStillEndsTheState() {
        var adapter = ClaudeAdapter()
        _ = adapter.decode(status(#""status":"compacting""#))
        let outputs = adapter.decode(boundary(#"{"trigger":"manual","pre_tokens":9000,"post_tokens":100}"#))
        #expect(compactionEvents(outputs) == [CompactionActivity(active: false)])
        #expect(compactionEvents(adapter.decode(boundary("{}"))).isEmpty)
    }

    @Test func aRepeatedCompactingStatusKeepsTheFirstStart() {
        var adapter = ClaudeAdapter()
        adapter.now = { Self.compactStart }
        _ = adapter.decode(status(#""status":"compacting""#))
        adapter.now = { Self.compactStart.addingTimeInterval(5) }
        #expect(compactionEvents(adapter.decode(status(#""status":"compacting""#))).isEmpty)
    }

    @Test func aNewTurnForgetsACompactionThatNeverEnded() {
        var connection = ClaudeConnection()
        connection.beginTurn(idleCompaction: false)
        #expect(compactionEvents(connection.decode(line: status(#""status":"compacting""#))).map(\.active) == [true])
        // The turn ended (interrupt, exit) with no end status; the next compaction starts afresh.
        connection.beginTurn(idleCompaction: false)
        #expect(compactionEvents(connection.decode(line: status(#""status":"compacting""#))).map(\.active) == [true])
    }

    @Test func anIdleCompactionStaysSilent() throws {
        let lines = try ClaudeFixtures.lines("compact-manual")
        var connection = ClaudeConnection()
        connection.beginTurn(idleCompaction: true)
        let outputs = lines.flatMap { connection.decode(line: $0) }
        #expect(compactionEvents(outputs).isEmpty)
        #expect(notices(outputs).map(\.text) == ["Compacted while idle · 27k → 8.1k tokens"])
    }

    @Test func aTranscriptNeverShowsTheState() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        #expect(compactionEvents(adapter.decode(status(#""status":"compacting""#))).isEmpty)
    }

    // MARK: Idle compaction (#449)

    @Test func anIdleCompactionTurnSaysCompactedWhileIdle() throws {
        let lines = try ClaudeFixtures.lines("compact-manual")
        var connection = ClaudeConnection()
        connection.beginTurn(idleCompaction: true)
        let outputs = lines.flatMap { connection.decode(line: $0) }
        #expect(notices(outputs).map(\.text) == ["Compacted while idle · 27k → 8.1k tokens"])
        // The next turn is an ordinary one again.
        connection.beginTurn(idleCompaction: false)
        #expect(notices(connection.decode(line: boundary(#"{"trigger":"manual","pre_tokens":9000,"post_tokens":100}"#))).map(\.text)
            == ["Conversation compacted · 9k → 100 tokens"])
    }

    @Test func anIdleCompactionWithoutCountsIsJustTheLabel() {
        var connection = ClaudeConnection()
        connection.beginTurn(idleCompaction: true)
        #expect(notices(connection.decode(line: boundary("{}"))).map(\.text) == ["Compacted while idle"])
    }

    private func cacheTTLs(_ outputs: [ProviderOutput]) -> [Int] {
        outputs.compactMap { if case let .cacheTTL(seconds) = $0 { seconds } else { nil } }
    }

    private func assistant(cacheCreation: String, parent: String = "null") -> Data {
        Data(#"{"type":"assistant","message":{"id":"m1","model":"claude-test","role":"assistant","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":3,"cache_creation_input_tokens":40,"cache_read_input_tokens":9,"output_tokens":2\#(cacheCreation)}},"parent_tool_use_id":\#(parent)}"#.utf8)
    }

    @Test func aReplyThatWroteTheHourCacheReportsItsTTL() {
        var adapter = ClaudeAdapter()
        let hour = adapter.decode(assistant(cacheCreation: #","cache_creation":{"ephemeral_1h_input_tokens":40,"ephemeral_5m_input_tokens":0}"#))
        #expect(cacheTTLs(hour) == [3600])
        let fiveMinutes = adapter.decode(assistant(cacheCreation: #","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":40}"#))
        #expect(cacheTTLs(fiveMinutes) == [300])
        // Both written: the hour one is what the request asked for.
        let both = adapter.decode(assistant(cacheCreation: #","cache_creation":{"ephemeral_1h_input_tokens":1,"ephemeral_5m_input_tokens":40}"#))
        #expect(cacheTTLs(both) == [3600])
    }

    @Test(arguments: [
        #""#, #","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0}"#, #","cache_creation":null"#,
        #","cache_creation":{"ephemeral_1h_input_tokens":"x"}"#,
    ])
    func aReplyThatWroteNoCacheSaysNothingOfItsTTL(_ cacheCreation: String) {
        var adapter = ClaudeAdapter()
        #expect(cacheTTLs(adapter.decode(assistant(cacheCreation: cacheCreation))).isEmpty, "\(cacheCreation)")
    }

    @Test func aSubagentOrTranscriptReplySaysNothingOfTheTTL() {
        let hour = #","cache_creation":{"ephemeral_1h_input_tokens":40,"ephemeral_5m_input_tokens":0}"#
        var stream = ClaudeAdapter()
        #expect(cacheTTLs(stream.decode(assistant(cacheCreation: hour, parent: #""toolu_1""#))).isEmpty)
        var transcript = ClaudeAdapter(mode: .transcript)
        #expect(cacheTTLs(transcript.decode(assistant(cacheCreation: hour))).isEmpty)
    }

    @Test func recordedRepliesReportTheHourTTL() throws {
        var adapter = ClaudeAdapter()
        let outputs = try ClaudeFixtures.lines("text-turn").flatMap { adapter.decode($0) }
        #expect(cacheTTLs(outputs).last == 3600)
    }
}
