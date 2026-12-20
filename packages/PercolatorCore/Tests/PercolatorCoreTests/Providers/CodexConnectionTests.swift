import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Testing
import Synchronization

/// Replays the server side of recorded Codex runs through a `CodexConnection`.
enum CodexReplay {
    /// The server's messages of recording `name` (only launch `launch`, counted by `initialize`, when given), as lines.
    /// An answer to a client request is re-addressed to `percolator-ctl-<recorded id>`, the string id the daemon's
    /// channel would have sent (recorded ids are the recorder's numbers, which the connection treats as not its own).
    static func inbound(_ name: String, launch: Int? = nil) throws -> [Data] {
        var lines: [Data] = []
        var current = -1
        for line in try CodexFixtures.lines(name) {
            if line.direction == "out", line.method == "initialize" { current += 1 }
            guard line.direction == "in", launch == nil || launch == current, var message = line.message else { continue }
            if line.method == nil, let id = line.id { message["id"] = "percolator-ctl-\(id)" }
            lines.append(try JSONSerialization.data(withJSONObject: message))
        }
        return lines
    }

    static func decode(_ name: String, launch: Int? = nil, into connection: inout CodexConnection) throws -> [ProviderOutput] {
        try inbound(name, launch: launch).flatMap { connection.decode(line: $0) }
    }

    static func events(_ outputs: [ProviderOutput]) -> [AgentEvent] {
        outputs.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    static func line(_ text: String) -> Data { Data(text.utf8) }

    static func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

@Suite(.timeLimit(.minutes(1))) struct CodexConnectionTests {
    typealias Replay = CodexReplay

    static let turnThread = "01a193b7-73e8-7571-9618-9f7a629b8716"

    static func toolUses(_ events: [AgentEvent]) -> [ToolUse] {
        events.compactMap { event in
            guard case .assistantBlocks(let blocks) = event, case .toolUse(let use)? = blocks.blocks.first else { return nil }
            return use
        }
    }

    static func toolResults(_ events: [AgentEvent]) -> [ToolResult] {
        events.compactMap { if case .toolResult(let result) = $0 { result } else { nil } }
    }

    static func turnResults(_ events: [AgentEvent]) -> [TurnResult] {
        events.compactMap { if case .turnCompleted(let result) = $0 { result } else { nil } }
    }

    static func unrecognized(_ events: [AgentEvent]) -> [JSONValue] {
        events.compactMap { if case .unrecognized(let value) = $0 { value } else { nil } }
    }

    static func texts(_ events: [AgentEvent]) -> [ContentBlock] {
        events.compactMap { event in
            guard case .assistantBlocks(let blocks) = event, let block = blocks.blocks.first else { return nil }
            if case .toolUse = block { return nil }
            return block
        }
    }

    // MARK: Capabilities

    @Test func capabilitiesArePerTurnSettingsAndAnsweredPrompts() {
        let capabilities = CodexConnection().capabilities
        #expect(capabilities == ProviderCapabilities(
            liveSettings: false, backgroundTasks: false, askQuestion: false, settingsPerTurn: true, answersPrompts: true
        ))
        #expect(CodexConnection().displayName == "Codex")
        #expect(CodexConnection().stopTask(id: "t").isEmpty)
        #expect(CodexConnection().setting(.model("gpt"), requestID: "x") == nil)
    }

    // MARK: Recorded turn

    @Test func aRecordedTurnStreamsTextACommandAFileChangeAndCompletes() throws {
        var connection = CodexConnection()
        let outputs = try Replay.decode("turn", into: &connection)
        let events = Replay.events(outputs)
        #expect(Self.unrecognized(events).isEmpty, "\(Self.unrecognized(events))")

        // The thread answer is a control response, and the turn start announces the session on that thread.
        #expect(outputs.contains { if case .controlResponse("percolator-ctl-2", .success) = $0 { true } else { false } })
        let info = try #require(events.compactMap { if case .sessionStarted(let info) = $0 { info } else { nil } }.first)
        #expect(info.conversationID == Self.turnThread)
        #expect(info.model == "gpt-6.1-sol")
        #expect(info.cwd == "/work/project")

        // Agent text: deltas for the streaming block, then the final text.
        let deltas = events.compactMap { if case .blockDelta(let delta) = $0 { delta } else { nil } }
        #expect(deltas.allSatisfy { $0.kind == .text && $0.index == 0 })
        let first = "msg_01a856fb9f167efe016ae653d7a5208191b713ca53b6901627"
        #expect(deltas.filter { $0.messageID == first }.map(\.text).joined() == "I’ll list the directory and create `notes.txt` containing `hello`.\n")
        #expect(Self.texts(events) == [
            .text("I’ll list the directory and create `notes.txt` containing `hello`.\n"),
            .text("Ran `ls -la` and created `notes.txt` containing `hello`."),
        ])
        let finals = events.compactMap { if case .assistantBlocks(let blocks) = $0 { blocks } else { nil } }
        #expect(finals.last?.sentAt == Date(timeIntervalSince1970: 1_793_479_642_402 / 1000))

        // The command and the file change are tool rows, each started then completed under the item's id.
        let uses = Self.toolUses(events)
        #expect(uses.map(\.name) == ["commandExecution", "commandExecution", "fileChange", "fileChange"])
        let command = uses[1]
        #expect(command.id == "exec-68b45191-d037-4b91-9a9b-7b8837bbdc9a")
        #expect(command.input["command"] == .string("/bin/zsh -lc 'ls -la'"))
        #expect(command.input["commandActions"] == .array([.string("ls -la")]))
        #expect(command.input["cwd"] == .string("/work/project"))
        let change = uses[3]
        #expect(change.input["changes"] == .array([.object([
            "path": .string("/work/project/notes.txt"), "kind": .string("add"), "diff": .string("hello\n"),
        ])]))
        let results = Self.toolResults(events)
        #expect(results.map(\.toolUseID) == [command.id, change.id])
        #expect(results.allSatisfy { !$0.isError })
        #expect(results[0].content.hasPrefix("total 0\n"))
        #expect(results[1].content == "add /work/project/notes.txt\nhello\n")

        // Context and usage.
        let used = outputs.compactMap { if case .contextUsage(let used) = $0 { used } else { nil } }
        #expect(used == [21_213, 21_370])
        #expect(outputs.contains(.contextWindow(475_000, model: "gpt-6.1-sol")))
        let windows = outputs.compactMap { if case let .usageWindows(five, seven) = $0 { (five, seven) } else { nil } }
        #expect(windows.count == 2)
        #expect(windows.last?.0 == UsageWindow(utilization: 0.03, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300))
        #expect(windows.last?.1 == UsageWindow(utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080))
        #expect(!events.contains { if case .limitReached = $0 { true } else { false } })

        // The turn ends with the final answer, and nothing ends it before.
        #expect(Self.turnResults(events) == [TurnResult(
            isError: false, subtype: "success", text: "Ran `ls -la` and created `notes.txt` containing `hello`.", durationMs: 5644, costUSD: nil
        )])
        if case .event(.turnCompleted) = outputs.last {} else { Issue.record("the turn result isn't last") }
        // The user message item repeats the prompt the runner already showed.
        #expect(!events.contains { if case .userMessage = $0 { true } else { false } })
    }

    // MARK: Approvals

    @Test func aCommandApprovalIsAPermissionAnsweredUnderTheServersOwnIDZero() throws {
        for (name, decision, word) in [("approval-accept", PermissionDecision.allow, "accept"), ("approval-decline", .deny(message: nil), "decline")] {
            var connection = CodexConnection()
            let outputs = try Replay.decode(name, into: &connection)
            let requests = outputs.compactMap { output -> (PermissionRequest, JSONValue)? in
                if case let .permission(request, full) = output { (request, full) } else { nil }
            }
            #expect(requests.count == 1)
            let pair = try #require(requests.first)
            let request = pair.0
            let full: JSONValue = pair.1
            #expect(request.id == "codex-0")
            #expect(request.toolName == "commandExecution")
            #expect(request.toolUseID?.hasPrefix("exec-") == true)
            #expect(request.questions == nil)
            #expect(full["cwd"] == .string("/work/project"))
            #expect(request.input["command"]?.stringValue?.contains("touch") == true)
            // The answer echoes the id as a number, 0 included.
            let answer = connection.respond(requestID: request.id, decision: decision, input: full)
            #expect(String(decoding: answer, as: UTF8.self) == #"{"id":0,"result":{"decision":"\#(word)"}}"# + "\n")
            // Codex then says the request resolved.
            #expect(outputs.contains(.controlCancelled(requestID: "codex-0")))
            #expect(Self.turnResults(Replay.events(outputs)).count == 1)
        }
    }

    /// #1288: Codex asks before an MCP tool call with an elicitation; it is the person's card for the tool's row, answered
    /// `{action}` (a method-not-found answer read to the model as "user rejected MCP tool call").
    @Test func anMcpToolApprovalIsAPermissionAnsweredWithAnAction() throws {
        let cases: [(String, PermissionDecision, String)] = [
            ("mcp-approval-accept", .allow, #"{"action":"accept","content":{}}"#),
            ("mcp-approval-decline", .deny(message: nil), #"{"action":"decline"}"#),
        ]
        for (name, decision, result) in cases {
            var connection = CodexConnection()
            // Answered as the runner does, when the request arrives (before Codex says it resolved).
            var outputs: [ProviderOutput] = []
            var answers: [String] = []
            for line in try Replay.inbound(name) {
                let decoded = connection.decode(line: line)
                outputs += decoded
                for case let .permission(request, full) in decoded {
                    answers.append(String(decoding: connection.respond(requestID: request.id, decision: decision, input: full), as: UTF8.self))
                }
            }
            let requests = outputs.compactMap { output -> PermissionRequest? in
                if case let .permission(request, _) = output { request } else { nil }
            }
            #expect(requests.count == 1)
            let request = try #require(requests.first)
            #expect(request.id == "codex-0")
            #expect(request.toolName == "mcpToolCall")
            #expect(request.toolUseID?.hasPrefix("exec-") == true)
            #expect(request.input["tool"] == .string("stamp"))
            #expect(request.input["arguments"]?["label"] != nil)
            #expect(request.description?.contains("run tool \"stamp\"") == true)
            #expect(!outputs.contains { if case .unsupportedControlRequest = $0 { true } else { false } })
            #expect(answers == [#"{"id":0,"result":"# + result + "}\n"])
            #expect(outputs.contains(.controlCancelled(requestID: "codex-0")))
        }
    }

    /// The card belongs to the call it asks about: same server and arguments; never another server's or call's row.
    @Test func anMcpToolApprovalPicksTheRowOfItsOwnCall() {
        func started(_ id: String, server: String, label: String) -> Data {
            Replay.line(
                #"{"method":"item/started","params":{"threadId":"t","turnId":"u","item":{"type":"mcpToolCall","id":"\#(id)","# +
                    #""server":"\#(server)","tool":"stamp","status":"inProgress","arguments":{"label":"\#(label)"}}}}"#
            )
        }
        func ask(_ id: Int, server: String, label: String) -> Data {
            Replay.line(
                #"{"method":"mcpServer/elicitation/request","id":\#(id),"params":{"threadId":"t","serverName":"\#(server)","mode":"form","# +
                    #""_meta":{"codex_approval_kind":"mcp_tool_call","tool_params":{"label":"\#(label)"}},"message":"Allow?","# +
                    #""requestedSchema":{"type":"object","properties":{}}}}"#
            )
        }
        var connection = CodexConnection()
        _ = connection.decode(line: started("a-old", server: "a", label: "one"))
        _ = connection.decode(line: started("a-new", server: "a", label: "two"))
        _ = connection.decode(line: started("b-1", server: "b", label: "one"))
        let picks = [ask(1, server: "a", label: "one"), ask(2, server: "a", label: "two"), ask(3, server: "c", label: "one")].map { line in
            connection.decode(line: line).compactMap { if case .permission(let request, _) = $0 { request.toolUseID ?? "-" } else { nil } }
        }
        #expect(picks == [["a-old"], ["a-new"], ["-"]])
    }

    /// A late answer (after the turn ended, before Codex resolved the request) keeps the elicitation's shape.
    @Test func aLateMcpToolAnswerKeepsTheActionShape() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(
            #"{"method":"mcpServer/elicitation/request","id":7,"params":{"threadId":"t","serverName":"a","mode":"form","# +
                #""_meta":{"codex_approval_kind":"mcp_tool_call"},"message":"Allow?","requestedSchema":{"type":"object","properties":{}}}}"#
        ))
        _ = connection.decode(line: Replay.line(#"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","status":"completed"}}}"#))
        let answer = connection.respond(requestID: "codex-7", decision: .allow, input: .null)
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":7,"result":{"action":"accept","content":{}}}"# + "\n")
        // Once Codex resolved it, the id is forgotten.
        _ = connection.decode(line: Replay.line(
            #"{"method":"mcpServer/elicitation/request","id":8,"params":{"threadId":"t","serverName":"a","mode":"form","# +
                #""_meta":{"codex_approval_kind":"mcp_tool_call"},"message":"Allow?","requestedSchema":{"type":"object","properties":{}}}}"#
        ))
        _ = connection.decode(line: Replay.line(#"{"method":"serverRequest/resolved","params":{"threadId":"t","requestId":8}}"#))
        #expect(String(decoding: connection.respond(requestID: "codex-8", decision: .allow, input: .null), as: UTF8.self).contains("decision"))
    }

    @Test func anMcpToolApprovalWithoutAnOpenRowStillNamesServerAndArguments() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"mcpServer/elicitation/request","id":4,"params":{"threadId":"t","serverName":"figma","mode":"form","# +
                #""_meta":{"codex_approval_kind":"mcp_tool_call","tool_params":{"q":1}},"message":"Allow?","requestedSchema":{"type":"object","properties":{}}}}"#
        ))
        guard case .permission(let request, _)? = outputs.first else { Issue.record("no permission: \(outputs)"); return }
        #expect(request.toolUseID == nil)
        #expect(request.input["server"] == .string("figma"))
        #expect(request.input["arguments"] == .object(["q": .number(1)]))
        // A question answer (questions are off) declines, in the elicitation's own shape.
        let answer = connection.respond(requestID: request.id, decision: .answers([]), input: .null)
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":4,"result":{"action":"decline"}}"# + "\n")
    }

    @Test func anElicitationPercolatorCantShowIsCancelledWithANotice() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"mcpServer/elicitation/request","id":5,"params":{"threadId":"t","serverName":"linear","mode":"url","# +
                #""elicitationId":"e","url":"https://example.com","message":"Sign in"}}"#
        ))
        #expect(outputs.contains(.unsupportedControlRequest(id: "codex-5", subtype: "mcpServer/elicitation/request")))
        #expect(outputs.contains { if case .event(.notice(let notice)) = $0 { notice.text.contains("linear") } else { false } })
        let answer = connection.rejectUnsupported(requestID: "codex-5", message: "unused")
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":5,"result":{"action":"cancel"}}"# + "\n")
        // Anything else is still refused as an unknown method.
        let other = connection.rejectUnsupported(requestID: "codex-6", message: "nope")
        #expect(String(decoding: other, as: UTF8.self).contains("-32601"))
    }

    @Test func aDeclinedCommandCompletesItsRowAsAnError() throws {
        var connection = CodexConnection()
        let events = Replay.events(try Replay.decode("approval-decline", into: &connection))
        let result = try #require(Self.toolResults(events).first)
        #expect(result.isError)
        #expect(result.content == "Declined")
        #expect(Self.turnResults(events).first?.isError == false)
    }

    @Test func aQuestionAnswerDeclinesSinceQuestionsAreOff() {
        let answer = CodexConnection().respond(requestID: "codex-3", decision: .answers([QuestionAnswer(question: "q", answer: "a")]), input: .null)
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":3,"result":{"decision":"decline"}}"# + "\n")
    }

    @Test func aStringServerRequestIDIsEchoedAsAString() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"item/commandExecution/requestApproval","id":"req-7","params":{"threadId":"t","turnId":"u","itemId":"i","command":"ls","cwd":"/w"}}"#
        ))
        guard case .permission(let request, _)? = outputs.first else { Issue.record("no permission: \(outputs)"); return }
        #expect(request.id == "codex-s:req-7")
        let answer = connection.respond(requestID: request.id, decision: .allow, input: .null)
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":"req-7","result":{"decision":"accept"}}"# + "\n")
        #expect(connection.decode(line: Replay.line(#"{"method":"serverRequest/resolved","params":{"threadId":"t","requestId":"req-7"}}"#))
            == [.controlCancelled(requestID: "codex-s:req-7")])
    }

    @Test func aFileChangeApprovalShowsTheChangesItsItemStartedWith() throws {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(
            #"{"method":"item/started","params":{"item":{"type":"fileChange","id":"fc-1","changes":[{"path":"/w/a.txt","kind":{"type":"update","move_path":null},"diff":"@@ -1 +1 @@\n-a\n+b\n"}],"status":"inProgress"},"threadId":"t","turnId":"u","startedAtMs":1}}"#
        ))
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"item/fileChange/requestApproval","id":4,"params":{"threadId":"t","turnId":"u","itemId":"fc-1","reason":"needs write","startedAtMs":2}}"#
        ))
        guard case let .permission(request, full)? = outputs.first else { Issue.record("no permission: \(outputs)"); return }
        #expect(request.id == "codex-4")
        #expect(request.toolName == "fileChange")
        #expect(request.toolUseID == "fc-1")
        #expect(request.description == "needs write")
        #expect(full["changes"]?.arrayValue?.first?["path"] == .string("/w/a.txt"))
        #expect(full["changes"]?.arrayValue?.first?["kind"] == .string("update"))
        #expect(full["reason"] == .string("needs write"))
    }

    // MARK: Interrupt

    @Test func anInterruptNamesTheRunningTurnAndItsOpenCommandIsClosed() throws {
        var connection = CodexConnection()
        let lines = try Replay.inbound("interrupt")
        let cut = try #require(lines.firstIndex { line in
            let json = try? Replay.json(line)
            return json?["method"] == .string("item/started") && json?["params"]?["item"]?["type"] == .string("commandExecution")
        })
        #expect(connection.interrupt().isEmpty, "no turn yet, nothing to interrupt")
        var outputs = lines[...cut].flatMap { connection.decode(line: $0) }
        let interrupt = try Replay.json(connection.interrupt())
        #expect(interrupt["method"] == .string("turn/interrupt"))
        #expect(interrupt["id"]?.stringValue?.hasPrefix("percolator-") == true)
        #expect(interrupt["params"] == .object([
            "threadId": .string("01a193b7-d047-7073-9ef3-02fb0dee1f6e"), "turnId": .string("01a193b7-d212-7193-a318-c5e4b4d94430"),
        ]))
        outputs += lines[(cut + 1)...].flatMap { connection.decode(line: $0) }
        let events = Replay.events(outputs)
        // The command never completed: the connection closes its row before the turn's end.
        let results = Self.toolResults(events)
        #expect(results == [ToolResult(toolUseID: "exec-af59a44e-eb91-408f-b808-ecb44d3ee1d5", content: "Interrupted", isError: true, truncated: false)])
        let closed = try #require(events.firstIndex { if case .toolResult = $0 { true } else { false } })
        let ended = try #require(events.firstIndex { if case .turnCompleted = $0 { true } else { false } })
        #expect(closed < ended)
        #expect(Self.turnResults(events) == [TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: 3777, costUSD: nil)])
        #expect(connection.interrupt().isEmpty, "the turn is over")
        #expect(Self.unrecognized(events).isEmpty)
        // The closed row's input is dropped with it.
        #expect(connection.state.lock.withLock { $0.toolInputs.isEmpty && $0.streamed.isEmpty && $0.openTools.isEmpty })
    }

    @Test func theTurnStartAnswerNamesTheTurnBeforeTurnStarted() throws {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(#"{"id":"percolator-ctl-2","result":{"thread":{"id":"th-1","model":"m"}}}"#))
        _ = connection.decode(line: Replay.line(#"{"id":"percolator-ctl-3","result":{"turn":{"id":"tu-1","status":"inProgress","items":[]}}}"#))
        let interrupt = try Replay.json(connection.interrupt())
        #expect(interrupt["params"] == .object(["threadId": .string("th-1"), "turnId": .string("tu-1")]))
    }

    @Test func aFailedTurnClosesItsOpenRowsToo() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(
            #"{"method":"item/started","params":{"item":{"type":"mcpToolCall","id":"mcp-1","server":"docs","tool":"search","arguments":{"q":"x"},"status":"inProgress"},"threadId":"t","turnId":"u","startedAtMs":1}}"#
        ))
        // A message cut off mid-stream.
        _ = connection.decode(line: Replay.line(#"{"method":"item/agentMessage/delta","params":{"itemId":"m","delta":"x","threadId":"t","turnId":"u"}}"#))
        #expect(connection.state.lock.withLock { !$0.toolInputs.isEmpty && !$0.streamed.isEmpty })
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":{"message":"boom"}}}}"#
        )))
        #expect(Self.toolResults(events) == [ToolResult(toolUseID: "mcp-1", content: "The turn failed before this finished", isError: true, truncated: false)])
        #expect(Self.turnResults(events) == [TurnResult(isError: true, subtype: "failed", text: "boom", durationMs: nil, costUSD: nil)])
        #expect(connection.state.lock.withLock { $0.toolInputs.isEmpty && $0.streamed.isEmpty && $0.openTools.isEmpty })
    }

    // MARK: Auth failure

    @Test func retryNoticesAreSilentAndTheFinal401FailsTheTurnAsAnAuthFailure() throws {
        var connection = CodexConnection()
        // `account/read` is the recorder's own request; the daemon doesn't send it, and its answer is just a response.
        let outputs = try Replay.decode("auth-failure", into: &connection)
        let events = Replay.events(outputs)
        #expect(Self.unrecognized(events).isEmpty, "\(Self.unrecognized(events))")
        let result = try #require(Self.turnResults(events).first)
        #expect(Self.turnResults(events).count == 1)
        #expect(result.isError)
        #expect(result.subtype == "failed")
        #expect(result.text?.hasPrefix("unexpected status 401 Unauthorized") == true)
        #expect(connection.isAuthFailure(resultText: result.text ?? ""))
        #expect(connection.isAuthFailure(resultText: "anything, since this turn failed on a 401"))
        // The next prompt starts afresh.
        _ = connection.prompt(TurnRequest(text: "again", settings: nil, requestID: "percolator-ctl-9"))
        #expect(!connection.isAuthFailure(resultText: "Codex refused the request"))
        #expect(connection.isAuthFailure(resultText: "unexpected status 401 Unauthorized: Missing bearer"))
    }

    @Test func aRetryNoticeAloneFailsNothing() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#))
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"error","params":{"error":{"message":"Reconnecting... 1/5","codexErrorInfo":{"responseStreamDisconnected":{"httpStatusCode":401}}},"willRetry":true,"threadId":"t","turnId":"u"}}"#
        ))
        #expect(outputs.isEmpty)
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"completed"}}}"#
        )))
        #expect(Self.turnResults(events).first?.isError == false)
        #expect(!connection.isAuthFailure(resultText: "fine"))
    }

    @Test func aFinalErrorOutsideATurnShowsAsUnrecognized() {
        var connection = CodexConnection()
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"error","params":{"error":{"message":"no"},"willRetry":false,"threadId":"t","turnId":"u"}}"#
        )))
        #expect(Self.unrecognized(events).count == 1)
        #expect(Self.turnResults(events).isEmpty)
    }

    @Test func unauthorizedIsReadFromEveryErrorInfoShape() {
        #expect(CodexConnection.isUnauthorized(.object(["codexErrorInfo": .string("unauthorized")])))
        #expect(CodexConnection.isUnauthorized(.object(["codexErrorInfo": .object(["httpConnectionFailed": .object(["httpStatusCode": .number(401)])])])))
        #expect(CodexConnection.isUnauthorized(.object(["codexErrorInfo": .object(["responseStreamDisconnected": .object(["httpStatusCode": .number(401)])])])))
        #expect(!CodexConnection.isUnauthorized(.object(["codexErrorInfo": .object(["httpConnectionFailed": .object(["httpStatusCode": .number(500)])])])))
        #expect(!CodexConnection.isUnauthorized(.object(["message": .string("401")])))
        #expect(CodexConnection().isAuthFailure(stderr: "error: unexpected status 401 Unauthorized"))
        #expect(!CodexConnection().isAuthFailure(stderr: "panicked"))
    }

    // MARK: Limits

    @Test func aReachedWindowReportsTheLimitOnTheFullWindow() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1793497394},"secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1794001235},"rateLimitReachedType":"rate_limit_reached"}}}"#
        ))
        #expect(outputs == [
            .usageWindows(
                fiveHour: UsageWindow(utilization: 1, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300),
                sevenDay: UsageWindow(utilization: 0.4, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080)
            ),
            .event(.limitReached(AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_497_394)))),
        ])
        let weekly = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":10},"secondary":{"usedPercent":100,"resetsAt":1794001235},"rateLimitReachedType":null}}}"#
        ))
        #expect(weekly.last == .event(.limitReached(AgentLimit(kind: .weekly, resetsAt: Date(timeIntervalSince1970: 1_794_001_235)))))
        // A window without its length takes Codex's usual one; a reached type with no full window is still a limit.
        if case let .usageWindows(five, seven)? = weekly.first {
            #expect(five?.durationMinutes == 300)
            #expect(seven?.durationMinutes == 10_080)
        } else {
            Issue.record("no windows: \(weekly)")
        }
        let other = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":10},"rateLimitReachedType":"workspace_member_credits_depleted"}}}"#
        ))
        #expect(other.last == .event(.limitReached(AgentLimit(kind: .other))))
    }

    /// #1504: Codex flags the plan's limit with no window reading 100% (rounded, or a snapshot without windows). The limit
    /// goes on the fullest window (this snapshot's, else the last seen), with its reset time, so it can be resumed.
    @Test func aReachedLimitWithNoFullWindowGoesOnTheFullestWindow() {
        var connection = CodexConnection()
        func limits(_ text: String) -> [AgentLimit] {
            Replay.events(connection.decode(line: Replay.line(text))).compactMap { if case .limitReached(let limit) = $0 { limit } else { nil } }
        }
        let session = AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_497_394))
        #expect(limits(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":99,"windowDurationMins":300,"resetsAt":1793497394},"secondary":{"usedPercent":29,"windowDurationMins":10080,"resetsAt":1794001235},"rateLimitReachedType":"rate_limit_reached"}}}"#
        ) == [session])
        // The weekly window is the fuller one.
        #expect(limits(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":40,"resetsAt":1793497394},"secondary":{"usedPercent":99,"resetsAt":1794001235},"rateLimitReachedType":"rate_limit_reached"}}}"#
        ) == [AgentLimit(kind: .weekly, resetsAt: Date(timeIntervalSince1970: 1_794_001_235))])
        // A sparse snapshot (no windows) after one with windows uses the last seen.
        #expect(limits(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":98,"resetsAt":1793497394},"secondary":{"usedPercent":10}}}}"#).isEmpty)
        #expect(limits(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{"rateLimitReachedType":"rate_limit_reached"}}}"#) == [session])
        // A workspace's credits or usage have no window: still an other limit.
        #expect(limits(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":98,"resetsAt":1793497394},"rateLimitReachedType":"workspace_owner_usage_limit_reached"}}}"#
        ) == [AgentLimit(kind: .other)])
    }

    /// #1504: a turn refused for usage with no full window seen goes on the fullest window seen, not an other limit.
    @Test func aTurnRefusedForUsageWithNoFullWindowGoesOnTheFullestWindow() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":99,"resetsAt":1793497394},"secondary":{"usedPercent":29,"resetsAt":1794001235}}}}"#
        ))
        _ = connection.decode(line: Replay.line(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#))
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":{"message":"You've hit your usage limit","codexErrorInfo":"usageLimitExceeded"}}}}"#
        )))
        #expect(events.first == .limitReached(AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_497_394))))
    }

    /// A sign-in's outcome on an agent's own app-server (another app-server's sign-in, say) is ignored, never unrecognized.
    @Test func aLoginCompletedNotificationOnAnAgentConnectionIsIgnored() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(
            #"{"method":"account/login/completed","params":{"success":true,"error":null,"loginId":"l1"}}"#
        ))
        #expect(outputs.isEmpty)
    }

    /// Only Codex has a pre-turn account check: Claude's runner allocates no id and writes nothing for it.
    @Test func onlyCodexHasAPreTurnAccountCheck() throws {
        #expect(CodexConnection().hasAccountCheck)
        #expect(!ClaudeConnection().hasAccountCheck)
        #expect(ClaudeConnection().accountCheck(requestID: "x") == nil)
        let check = try #require(CodexConnection().accountCheck(requestID: "percolator-7"))
        let message = try JSONDecoder().decode(JSONValue.self, from: check)
        #expect(message["method"] == .string(CodexWire.accountRead))
        #expect(message["params"] == .object(["refreshToken": .bool(false)]))
        #expect(CodexConnection().accountCheckSaysSignedOut(.object(["account": .null])))
        #expect(!CodexConnection().accountCheckSaysSignedOut(.object(["account": .object(["type": .string("apiKey")])])))
        #expect(!CodexConnection().accountCheckSaysSignedOut(.string("garbled")))
    }

    /// The live notification maps its windows as `account/rateLimits/read` does (`usageWindows`): by length, not slot.
    @Test func aLiveUpdateMapsWindowsByLengthNotSlot() {
        var connection = CodexConnection()
        // A lone weekly window in `primary` is the weekly one.
        let lone = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":30,"windowDurationMins":10080,"resetsAt":1794001235},"secondary":null}}}"#
        ))
        #expect(lone == [.usageWindows(
            fiveHour: nil, sevenDay: UsageWindow(utilization: 0.3, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080)
        )])
        // Two windows of one length: the first slot's wins, the other is dropped (never put in the wrong slot).
        let collision = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":10080},"secondary":{"usedPercent":20,"windowDurationMins":10080}}}}"#
        ))
        #expect(collision == [.usageWindows(fiveHour: nil, sevenDay: UsageWindow(utilization: 0.1, resetsAt: nil, durationMinutes: 10_080))])
        // Swapped slots land by their lengths.
        let swapped = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":70,"windowDurationMins":10080},"secondary":{"usedPercent":5,"windowDurationMins":300}}}}"#
        ))
        #expect(swapped == [.usageWindows(
            fiveHour: UsageWindow(utilization: 0.05, resetsAt: nil, durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0.7, resetsAt: nil, durationMinutes: 10_080)
        )])
    }

    @Test func aLimitIsReportedOnceWhileItHolds() {
        var connection = CodexConnection()
        func limits(_ text: String) -> [AgentLimit] {
            Replay.events(connection.decode(line: Replay.line(text))).compactMap { if case .limitReached(let limit) = $0 { limit } else { nil } }
        }
        let full = #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":1793497394}}}}"#
        let session = AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_497_394))
        #expect(limits(full) == [session])
        // The same snapshot again (Codex sends one after every request) says nothing new.
        #expect(limits(full).isEmpty)
        // A later reset time is a change; so is the weekly window filling.
        #expect(limits(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":1793500000}}}}"#)
            == [AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_500_000))])
        #expect(limits(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":20},"secondary":{"usedPercent":100}}}}"#)
            == [AgentLimit(kind: .weekly)])
        // Once a snapshot shows no limit, the next full one is reported again.
        #expect(limits(#"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":20}}}}"#).isEmpty)
        #expect(limits(full) == [session])
    }

    @Test func aTurnRefusedForRateWithNoSnapshotReportsAnOtherLimit() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#))
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":{"message":"Rate limit reached","codexErrorInfo":"rateLimitExceeded"}}}}"#
        )))
        #expect(events == [
            .limitReached(AgentLimit(kind: .other)),
            .turnCompleted(TurnResult(isError: true, subtype: "failed", text: "Rate limit reached", durationMs: nil, costUSD: nil, hitLimit: true)),
        ])
    }

    @Test func aTurnRefusedForUsageReportsTheLimitBeforeItsResult() {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(
            #"{"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":1793497394}}}}"#
        ))
        _ = connection.decode(line: Replay.line(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#))
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":{"message":"You've hit your usage limit","codexErrorInfo":"usageLimitExceeded"}}}}"#
        )))
        #expect(events == [
            .limitReached(AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_793_497_394))),
            .turnCompleted(TurnResult(isError: true, subtype: "failed", text: "You've hit your usage limit", durationMs: nil, costUSD: nil, hitLimit: true)),
        ])
    }

    // MARK: Other recordings

    @Test func aResumedThreadIsReadyWithItsSettingsAndItsBookkeepingIsQuiet() throws {
        let lines = try CodexFixtures.lines("resume")
        // The answer to the recorder's `thread/resume`, found by that request's id.
        let request = try #require(lines.first { $0.direction == "out" && $0.method == "thread/resume" })
        let requestID = try #require(request.id.map { "\($0)" })
        let answer = try #require(lines.first { line in
            line.direction == "in" && line.method == nil && line.id.map { "\($0)" } == requestID
        })
        let result = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: answer.message?["result"] ?? [:]))
        #expect(CodexConnection().parse(result, for: .threadResume) == .threadReady(
            id: "01a193b7-e60f-78a3-8e1e-4affa8ca2d6e", model: "gpt-6.1-sol", effort: "low", permissionMode: nil
        ))
        var connection = CodexConnection()
        let events = Replay.events(try Replay.decode("resume", launch: 1, into: &connection))
        // `thread/goal/cleared` and the paging answers show nothing; the follow-up turn answers from the history.
        #expect(Self.unrecognized(events).isEmpty, "\(Self.unrecognized(events))")
        #expect(Self.texts(events).last == .text("pineapple"))
    }

    @Test func aThreadStartAnswerIsReadyAndNamesTheModeItRunsWith() {
        let result: JSONValue = .object([
            "thread": .object(["id": .string("th"), "model": .string("thread-model")]),
            "approvalPolicy": .string("never"), "sandbox": .object(["type": .string("dangerFullAccess")]), "reasoningEffort": .string("high"),
        ])
        #expect(CodexConnection().parse(result, for: .threadStart) == .threadReady(id: "th", model: "thread-model", effort: "high", permissionMode: "full-access"))
        #expect(CodexConnection().parse(.object([:]), for: .threadStart) == .threadReady(id: "", model: nil, effort: nil, permissionMode: nil))
        // Codex's `initialize` carries no catalog or plan (a Claude-shaped report would clear the stored plan).
        #expect(CodexConnection().parse(.object(["userAgent": .string("x")]), for: .initialize) == .acknowledged)
        #expect(CodexConnection().parse(.object([:]), for: .modelList) == .acknowledged)
    }

    @Test func theCatalogRecordingIsAnswersOnly() throws {
        var connection = CodexConnection()
        let outputs = try Replay.decode("catalog", into: &connection)
        #expect(!outputs.isEmpty)
        #expect(outputs.allSatisfy { if case .controlResponse(_, .success) = $0 { true } else { false } })
    }

    @Test func thePlanRecordingHasAnEmptyReasoningItemThatShowsNothing() throws {
        var connection = CodexConnection()
        let events = Replay.events(try Replay.decode("plan", into: &connection))
        #expect(Self.unrecognized(events).isEmpty, "\(Self.unrecognized(events))")
        #expect(!Self.texts(events).contains { if case .thinking = $0 { true } else { false } })
        #expect(Self.turnResults(events).count == 1)
    }

    @Test func theUnreproducibleQuestionIsRefusedAsUnsupported() throws {
        var connection = CodexConnection()
        let outputs = try Replay.decode("user-input", into: &connection)
        #expect(outputs.contains(.unsupportedControlRequest(id: "codex-0", subtype: "item/tool/requestUserInput")))
        #expect(!outputs.contains { if case .permission = $0 { true } else { false } })
        let refusal = connection.rejectUnsupported(requestID: "codex-0", message: "Percolator doesn't handle item/tool/requestUserInput requests")
        #expect(String(decoding: refusal, as: UTF8.self)
            == #"{"error":{"code":-32601,"message":"Percolator doesn't handle item/tool/requestUserInput requests"},"id":0}"# + "\n")
    }

    // MARK: Reasoning and other items

    /// #1291: Codex writing to, or waiting on (empty `stdin`), a command it still runs adds nothing to its row; never
    /// an unrecognized tile.
    @Test(arguments: ["", "y\n"])
    func aTerminalInteractionWithARunningCommandShowsNothing(stdin: String) {
        var connection = CodexConnection()
        let line = #"{"method":"item/commandExecution/terminalInteraction","params":{"itemId":"exec-1","processId":"40964","#
            + #""stdin":"\#(stdin.replacingOccurrences(of: "\n", with: "\\n"))","threadId":"t","turnId":"u"}}"#
        #expect(connection.decode(line: Replay.line(line)).isEmpty)
    }

    @Test func reasoningSummariesStreamAsOneThinkingBlock() {
        var connection = CodexConnection()
        func decode(_ text: String) -> [AgentEvent] { Replay.events(connection.decode(line: Replay.line(text))) }
        #expect(decode(#"{"method":"item/started","params":{"item":{"type":"reasoning","id":"rs","summary":[],"content":[]},"threadId":"t","turnId":"u","startedAtMs":1}}"#).isEmpty)
        #expect(decode(#"{"method":"item/reasoning/summaryPartAdded","params":{"itemId":"rs","summaryIndex":0,"threadId":"t","turnId":"u"}}"#).isEmpty)
        #expect(decode(#"{"method":"item/reasoning/summaryTextDelta","params":{"itemId":"rs","delta":"First","summaryIndex":0,"threadId":"t","turnId":"u"}}"#)
            == [.blockDelta(BlockDelta(messageID: "rs", index: 0, kind: .thinking, text: "First"))])
        #expect(decode(#"{"method":"item/reasoning/summaryPartAdded","params":{"itemId":"rs","summaryIndex":1,"threadId":"t","turnId":"u"}}"#)
            == [.blockDelta(BlockDelta(messageID: "rs", index: 0, kind: .thinking, text: "\n\n"))])
        #expect(decode(#"{"method":"item/reasoning/textDelta","params":{"itemId":"rs","delta":"raw","contentIndex":0,"threadId":"t","turnId":"u"}}"#).isEmpty)
        #expect(decode(#"{"method":"item/completed","params":{"item":{"type":"reasoning","id":"rs","summary":["First","Second"],"content":[]},"threadId":"t","turnId":"u","completedAtMs":2000}}"#)
            == [.assistantBlocks(AssistantBlocks(messageID: "rs", parentToolUseID: nil, startIndex: 0, blocks: [.thinking("First\n\nSecond")], sentAt: Date(timeIntervalSince1970: 2)))])
        // A streamed item whose final form is empty is still finished (empty), not left half-streamed.
        _ = decode(#"{"method":"item/agentMessage/delta","params":{"itemId":"m","delta":"x","threadId":"t","turnId":"u"}}"#)
        #expect(decode(#"{"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m","text":""},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
            == [.assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [.text("")], sentAt: Date(timeIntervalSince1970: 0.001)))])
    }

    @Test func mcpWebSearchAndImageItemsAreToolRows() {
        var connection = CodexConnection()
        func decode(_ text: String) -> [AgentEvent] { Replay.events(connection.decode(line: Replay.line(text))) }
        let mcp = decode(#"{"method":"item/completed","params":{"item":{"type":"mcpToolCall","id":"mcp","server":"docs","tool":"search","arguments":{"q":"swift"},"status":"completed","result":{"content":[{"type":"text","text":"found"},{"type":"image"}]}},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
        #expect(Self.toolUses(mcp).first?.input == .object(["server": .string("docs"), "tool": .string("search"), "arguments": .object(["q": .string("swift")])]))
        #expect(Self.toolResults(mcp) == [ToolResult(toolUseID: "mcp", content: "found\n[image]", isError: false, truncated: false)])
        let failed = decode(#"{"method":"item/completed","params":{"item":{"type":"mcpToolCall","id":"mcp2","server":"docs","tool":"search","arguments":{},"status":"failed","error":{"message":"down"}},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
        #expect(Self.toolResults(failed) == [ToolResult(toolUseID: "mcp2", content: "down", isError: true, truncated: false)])
        let search = decode(#"{"method":"item/completed","params":{"item":{"type":"webSearch","id":"ws","query":"codex app-server","action":{"type":"search","query":"codex app-server"}},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
        #expect(Self.toolUses(search).first?.name == "webSearch")
        #expect(Self.toolUses(search).first?.input["query"] == .string("codex app-server"))
        #expect(Self.toolResults(search).first?.isError == false)
        let image = decode(#"{"method":"item/completed","params":{"item":{"type":"imageView","id":"iv","path":"/w/shot.png"},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
        #expect(Self.toolUses(image).first?.input == .object(["path": .string("/w/shot.png")]))
        #expect(Self.toolResults(image).first?.content == "/w/shot.png")
        let exit = decode(#"{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"c","command":"false","cwd":"/w","status":"failed","commandActions":[],"aggregatedOutput":"","exitCode":1},"threadId":"t","turnId":"u","completedAtMs":1}}"#)
        #expect(Self.toolResults(exit) == [ToolResult(toolUseID: "c", content: "Exit code 1", isError: true, truncated: false)])
    }

    /// `ToolSummary` (PercolatorUI) reads a Codex browser tool's url at `input.arguments.url`; its test builds that literal.
    @Test func aPercolatorBrowserOpenItemNestsItsArgumentsUnderArguments() throws {
        let item = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"type":"mcpToolCall","id":"b1","server":"percolator","tool":"browser_open","arguments":{"url":"http://localhost:5173/","region":"main"},"status":"completed"}"#.utf8))
        let use = try #require(CodexItemMapper.toolUse(item))
        #expect(use.name == "mcpToolCall")
        #expect(use.input["server"] == .string("percolator"))
        #expect(use.input["tool"] == .string("browser_open"))
        #expect(use.input["arguments"]?["url"] == .string("http://localhost:5173/"))
        #expect(use.input["url"] == nil)
    }

    // MARK: Tolerance

    @Test func anUnknownItemTypeIsAGenericRow() {
        var connection = CodexConnection()
        let started = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"item/started","params":{"item":{"type":"collabAgentToolCall","id":"co","tool":"spawn","prompt":"help","status":"inProgress","model":null},"threadId":"t","turnId":"u","startedAtMs":1}}"#
        )))
        #expect(Self.toolUses(started) == [ToolUse(id: "co", name: "collabAgentToolCall", input: .object(["tool": .string("spawn"), "prompt": .string("help")]))])
        let completed = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"item/completed","params":{"item":{"type":"collabAgentToolCall","id":"co","tool":"spawn","prompt":"help","status":"completed"},"threadId":"t","turnId":"u","completedAtMs":1}}"#
        )))
        #expect(Self.toolResults(completed) == [ToolResult(toolUseID: "co", content: "completed", isError: false, truncated: false)])
        // Completed, so nothing is left open for the turn's end to close.
        let end = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"interrupted"}}}"#
        )))
        #expect(Self.toolResults(end).isEmpty)
    }

    @Test func unknownNotificationsAndMalformedLinesAreUnrecognized() {
        var connection = CodexConnection()
        let unknown = Replay.events(connection.decode(line: Replay.line(#"{"method":"thread/realtime/started","params":{"threadId":"t"}}"#)))
        #expect(unknown.count == 1)
        #expect(Self.unrecognized(unknown).first?["method"] == .string("thread/realtime/started"))
        #expect(connection.decode(line: Replay.line("not json")) == [.event(.unrecognized(.string("not json")))])
        #expect(connection.decode(line: Replay.line("[1,2]")) == [.event(.unrecognized(.string("[1,2]")))])
        #expect(Self.unrecognized(Replay.events(connection.decode(line: Replay.line(#"{"neither":"request nor answer"}"#)))).count == 1)
        // An item without an id or type can't be a row.
        #expect(Self.unrecognized(Replay.events(connection.decode(line: Replay.line(
            #"{"method":"item/completed","params":{"item":{"text":"?"},"threadId":"t","turnId":"u","completedAtMs":1}}"#
        )))).count == 1)
        // Every ignored notification shows nothing.
        for method in CodexWire.ignoredNotifications {
            #expect(connection.decode(line: Replay.line(#"{"method":"\#(method)","params":{}}"#)).isEmpty, "\(method)")
        }
    }

    @Test func warningsAndDeprecationsAreNotices() {
        var connection = CodexConnection()
        func decoded(_ line: String) -> [AgentEvent] { Replay.events(connection.decode(line: Replay.line(line))) }
        #expect(decoded(#"{"method":"warning","params":{"message":"Disk nearly full","threadId":null}}"#)
            == [.notice(AgentNotice(level: .warning, text: "Disk nearly full"))])
        #expect(decoded(#"{"method":"configWarning","params":{"summary":"Codex could not find bubblewrap on PATH.","details":null}}"#)
            == [.notice(AgentNotice(level: .warning, text: "Codex could not find bubblewrap on PATH."))])
        #expect(decoded(#"{"method":"configWarning","params":{"summary":"Bad key","details":"line 3: unknown","path":"/c.toml"}}"#)
            == [.notice(AgentNotice(level: .warning, text: "Bad key\nline 3: unknown"))])
        #expect(decoded(#"{"method":"deprecationNotice","params":{"summary":"`foo` is deprecated","details":"Use `bar`."}}"#)
            == [.notice(AgentNotice(level: .info, text: "`foo` is deprecated\nUse `bar`."))])
    }

    @Test func aConfigWarningRepeatedAsAWarningShowsOnce() {
        var connection = CodexConnection()
        func decoded(_ line: String) -> [AgentEvent] { Replay.events(connection.decode(line: Replay.line(line))) }
        let config = #"{"method":"configWarning","params":{"summary":"1 setting ignored.\n  `a.b` is ignored.","details":null}}"#
        let repeated = #"{"method":"warning","params":{"message":"1 setting ignored.\n  `a.b` is ignored.","threadId":"t"}}"#
        #expect(decoded(config) == [.notice(AgentNotice(level: .warning, text: "1 setting ignored.\n  `a.b` is ignored."))])
        #expect(decoded(repeated).isEmpty)
        #expect(decoded(config).isEmpty)
        let other = #"{"method":"warning","params":{"message":"Reconnecting","threadId":"t"}}"#
        #expect(decoded(other) == decoded(other))
        #expect(decoded(other).count == 1)
    }

    @Test func aGuardianWarningIsAWarningNotice() {
        var connection = CodexConnection()
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"guardianWarning","params":{"message":"Command blocked by guardian","threadId":"t"}}"#
        )))
        #expect(events == [.notice(AgentNotice(level: .warning, text: "Command blocked by guardian"))])
    }

    @Test func aGuardianWarningWithoutAMessageShowsNothing() {
        var connection = CodexConnection()
        #expect(connection.decode(line: Replay.line(#"{"method":"guardianWarning","params":{"threadId":"t"}}"#)).isEmpty)
        #expect(connection.decode(line: Replay.line(#"{"method":"guardianWarning","params":{"message":"  ","threadId":"t"}}"#)).isEmpty)
    }

    @Test func aWarningWithNothingToShowKeepsItsOldBehavior() {
        var connection = CodexConnection()
        for method in ["warning", "configWarning"] {
            #expect(connection.decode(line: Replay.line(#"{"method":"\#(method)","params":{}}"#)).isEmpty, "\(method)")
            #expect(connection.decode(line: Replay.line(#"{"method":"\#(method)","params":{"message":" ","summary":""}}"#)).isEmpty, "\(method)")
        }
        let deprecation = Replay.events(connection.decode(line: Replay.line(#"{"method":"deprecationNotice","params":{"details":null}}"#)))
        #expect(Self.unrecognized(deprecation).first?["method"] == .string("deprecationNotice"))
    }

    @Test func aHugeWarningIsCapped() {
        var connection = CodexConnection()
        let message = String(repeating: "w", count: CodexWire.maxPayloadStringLength * 3)
        let events = Replay.events(connection.decode(line: Replay.line(#"{"method":"warning","params":{"message":"\#(message)"}}"#)))
        guard case let .notice(notice)? = events.first else { Issue.record("expected a notice, got \(events)"); return }
        #expect(notice.text.count < CodexWire.maxPayloadStringLength + 100)
        #expect(notice.text.hasSuffix("[truncated \(message.count - CodexWire.maxPayloadStringLength) characters]"))
    }

    @Test func anUnknownTurnStatusEndsTheTurnAsAnError() {
        var connection = CodexConnection()
        let events = Replay.events(connection.decode(line: Replay.line(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"paused"}}}"#
        )))
        #expect(Self.turnResults(events) == [TurnResult(isError: true, subtype: "paused", text: nil, durationMs: nil, costUSD: nil)])
    }

    @Test func anUnknownServerRequestIsRefusedWithMethodNotFound() {
        var connection = CodexConnection()
        let outputs = connection.decode(line: Replay.line(#"{"method":"item/tool/call","id":12,"params":{"tool":"x"}}"#))
        #expect(outputs == [.unsupportedControlRequest(id: "codex-12", subtype: "item/tool/call")])
        let refusal = String(decoding: connection.rejectUnsupported(requestID: "codex-12", message: "no"), as: UTF8.self)
        #expect(refusal == #"{"error":{"code":-32601,"message":"no"},"id":12}"# + "\n")
        // A request whose id is neither a number nor a string can't be answered: shown, not refused.
        let odd = Replay.events(connection.decode(line: Replay.line(#"{"method":"item/tool/call","id":true,"params":{}}"#)))
        #expect(Self.unrecognized(odd).count == 1)
    }

    @Test func answersToTheDaemonsRequestsAreControlResponses() {
        var connection = CodexConnection()
        #expect(connection.decode(line: Replay.line(#"{"id":"percolator-ctl-1","result":{"userAgent":"x"}}"#))
            == [.controlResponse(requestID: "percolator-ctl-1", result: .success(.object(["userAgent": .string("x")])))])
        #expect(connection.decode(line: Replay.line(#"{"id":"percolator-ctl-2","error":{"code":-32600,"message":"no rollout found"}}"#))
            == [.controlResponse(requestID: "percolator-ctl-2", result: .failure(ProviderFailure(message: "no rollout found", refused: true)))])
        // Another process is the thread's writer (as 0.165.0 says it): refused, and a conflict, so nothing falls back.
        let held = "thread 01a193b7-e60f-78a3-8e1e-4affa8ca2d6e already has an active writer"
        #expect(connection.decode(line: Replay.line(#"{"id":"percolator-ctl-3","error":{"code":-32600,"message":"\#(held)"}}"#))
            == [.controlResponse(requestID: "percolator-ctl-3", result: .failure(ProviderFailure(message: held, refused: true, conflict: true)))])
        // A numeric id isn't one the daemon sent.
        #expect(connection.decode(line: Replay.line(#"{"id":5,"result":{}}"#)).isEmpty)
    }

    // MARK: Encoding

    @Test func theHandshakeInitializesThenStartsAThreadInTheWorkspace() async throws {
        var counter = 0
        let steps = await CodexConnection().handshake(
            HandshakeContext(.new(id: nil), settings: AgentSettings(model: "gpt-6.1-sol", permissionMode: "read-only"), workspace: URL(fileURLWithPath: "/w/p"))
        ) {
            counter += 1
            return "percolator-ctl-\(counter)"
        }
        try #require(steps.count == 3)
        guard case let .request(initialize, awaited: true, timeout: nil) = steps[0] else { Issue.record("\(steps[0])"); return }
        #expect(initialize.kind == .initialize)
        let initializeJSON = try Replay.json(initialize.message)
        #expect(initializeJSON["id"] == .string("percolator-ctl-1"))
        #expect(initializeJSON["method"] == .string("initialize"))
        #expect(initializeJSON["params"]?["clientInfo"]?["name"] == .string("percolator"))
        #expect(initializeJSON["params"]?["clientInfo"]?["title"] == .string("Percolator"))
        #expect(initializeJSON["params"]?["clientInfo"]?["version"]?.stringValue?.isEmpty == false)
        #expect(initializeJSON["params"]?["capabilities"] == nil, "no experimentalApi")
        #expect(steps[1] == .notify(Data(#"{"method":"initialized"}"#.utf8 + [0x0A])))
        guard case let .request(start, awaited: true, startTimeout) = steps[2] else { Issue.record("\(steps[2])"); return }
        #expect(startTimeout == CodexConnection.defaultThreadTimeout)
        #expect(start.kind == .threadStart)
        #expect(try Replay.json(start.message) == .object([
            "id": .string("percolator-ctl-2"), "method": .string("thread/start"),
            "params": .object([
                "cwd": .string("/w/p"), "sandbox": .string("read-only"), "approvalPolicy": .string("on-request"), "model": .string("gpt-6.1-sol"),
                "approvalsReviewer": .string("user"),
            ]),
        ]))
        #expect(start.message.last == 0x0A)
    }

    @Test func aResumeFallsBackToAFreshThread() async throws {
        var counter = 0
        let context = HandshakeContext(.resume("01a193b7-e60f-78a3-8e1e-4affa8ca2d6e"), settings: nil, workspace: URL(fileURLWithPath: "/w"))
        let steps = await CodexConnection().handshake(context) {
            counter += 1
            return "percolator-ctl-\(counter)"
        }
        try #require(steps.count == 3)
        guard case let .fallback(resume, otherwise, timeout) = steps[2] else { Issue.record("\(steps[2])"); return }
        #expect(timeout == CodexConnection.defaultThreadTimeout)
        #expect(resume.kind == .threadResume)
        #expect(try Replay.json(resume.message)["params"] == .object([
            "threadId": .string("01a193b7-e60f-78a3-8e1e-4affa8ca2d6e"), "excludeTurns": .bool(true), "approvalsReviewer": .string("user"),
        ]))
        #expect(otherwise.kind == .threadStart)
        #expect(try Replay.json(otherwise.message)["method"] == .string("thread/start"))
        #expect(Set([resume.requestID, otherwise.requestID]) == ["percolator-ctl-2", "percolator-ctl-3"])
        // An id that couldn't be a thread (it would go into argv) isn't resumed.
        let invalid = await CodexConnection().handshake(HandshakeContext(.resume("../x"), settings: nil, workspace: URL(fileURLWithPath: "/w"))) { "id" }
        guard case let .request(fresh, awaited: true, _) = invalid[2] else { Issue.record("\(invalid[2])"); return }
        #expect(fresh.kind == .threadStart)
    }

    @Test func aPromptStartsATurnOnTheThreadWithItsSettings() throws {
        var connection = CodexConnection()
        // The thread's own defaults (the person's Codex config), which the turn's pick overrides.
        _ = connection.decode(line: Replay.line(#"{"id":"percolator-ctl-2","result":{"thread":{"id":"th-1","model":"gpt-6.1-sol"},"reasoningEffort":"medium"}}"#))
        let turn = TurnRequest(text: "hi \"there\"", settings: AgentSettings(model: "gpt-6.1-sol", effort: "low", permissionMode: "full-access"), requestID: "percolator-ctl-3")
        #expect(try Replay.json(connection.prompt(turn)) == .object([
            "id": .string("percolator-ctl-3"), "method": .string("turn/start"),
            "params": .object([
                "threadId": .string("th-1"),
                "input": .array([.object(["type": .string("text"), "text": .string("hi \"there\"")])]),
                "model": .string("gpt-6.1-sol"), "effort": .string("low"), "summary": .string("auto"),
                "approvalPolicy": .string("never"), "approvalsReviewer": .string("user"), "sandboxPolicy": .object(["type": .string("dangerFullAccess")]),
            ]),
        ]))
        // The turn's start then announces what it runs with: the effort sent, not the thread's default.
        let events = Replay.events(connection.decode(line: Replay.line(#"{"method":"turn/started","params":{"threadId":"th-1","turn":{"id":"u","items":[],"status":"inProgress"}}}"#)))
        #expect(events == [.sessionStarted(AgentSessionInfo(
            conversationID: "th-1", model: "gpt-6.1-sol", cwd: nil, permissionMode: "full-access", slashCommands: [], agentVersion: nil, effort: "low"
        ))])
    }

    private static func resolvedImage(_ number: Int, _ name: String, _ image: PreparedImage?, seed: String = "i") -> ResolvedAttachment {
        let info = AttachmentInfo(id: AttachmentID(hashing: Data(seed.utf8)), name: name, kind: .image, mimeType: "image/heic", size: 1)
        return ResolvedAttachment(number: number, info: info, path: URL(fileURLWithPath: "/s/sha/\(name)"), image: image)
    }

    private func attachmentInput(_ text: String, _ attachments: [ResolvedAttachment], preamble: String? = nil) throws -> JSONValue? {
        var connection = CodexConnection()
        _ = connection.decode(line: Replay.line(#"{"id":"percolator-ctl-2","result":{"thread":{"id":"th-1"}}}"#))
        let turn = TurnRequest(text: text, settings: nil, requestID: "percolator-ctl-3", attachments: attachments, preamble: preamble)
        return try Replay.json(connection.prompt(turn))["params"]?["input"]
    }

    /// The daemon's one-time note (#758) goes first, in the same text item as the person's text.
    @Test func aPreambleLeadsTheFirstTextItemWithAndWithoutAttachments() throws {
        #expect(try attachmentInput("hi", [], preamble: "note\n\n") == .array([.object(["type": .string("text"), "text": .string("note\n\nhi")])]))
        let image = Self.resolvedImage(1, "a.png", .file(URL(fileURLWithPath: "/s/a.png")))
        #expect(try attachmentInput("[Image #1] x", [image], preamble: "note\n\n") == .array([
            .object(["type": .string("text"), "text": .string("note\n\n[Image #1]")]),
            .object(["type": .string("localImage"), "path": .string("/s/a.png")]),
            .object(["type": .string("text"), "text": .string(" x")]),
        ]))
    }

    @Test func aPromptWithAttachmentsSendsOrderedTextAndLocalImageItems() throws {
        let image = Self.resolvedImage(1, "a.heic", .file(URL(fileURLWithPath: "/s/sha/.converted.png")))
        let broken = Self.resolvedImage(3, "b.heic", .unavailable)
        let file = ResolvedAttachment(number: 2, info: AttachmentInfo(id: AttachmentID(hashing: Data("f".utf8)), name: "b.log", kind: .file, mimeType: "text/plain", size: 1),
                                      path: URL(fileURLWithPath: "/s/b.log"))
        let input = try attachmentInput("see [Image #1] and [File #2] [Image #3]", [image, file, broken])
        #expect(input == .array([
            .object(["type": .string("text"), "text": .string("see [Image #1]")]),
            .object(["type": .string("localImage"), "path": .string("/s/sha/.converted.png")]),
            .object(["type": .string("text"), "text": .string(" and [File #2: /s/b.log] [Image #3: /s/sha/b.heic]")]),
        ]))
    }

    @Test func aRepeatedStrayAndAppendedImageKeepTheirOrder() throws {
        let one = Self.resolvedImage(1, "a.png", .file(URL(fileURLWithPath: "/s/a.png")))
        let two = Self.resolvedImage(2, "b.png", .file(URL(fileURLWithPath: "/s/b.png")), seed: "j")
        // #1 twice, #9 unknown stays text, #2 not mentioned is appended after a newline.
        let input = try attachmentInput("[Image #1] x [Image #9] [Image #1]", [one, two])
        func local(_ path: String) -> JSONValue { .object(["type": .string("localImage"), "path": .string(path)]) }
        #expect(input == .array([
            .object(["type": .string("text"), "text": .string("[Image #1]")]), local("/s/a.png"),
            .object(["type": .string("text"), "text": .string(" x [Image #9] [Image #1]")]), local("/s/a.png"),
            .object(["type": .string("text"), "text": .string("\n[Image #2]")]), local("/s/b.png"),
        ]))
    }

    @Test func anUnpreparedImageIsSentByItsStoredPath() throws {
        let input = try attachmentInput("[Image #1]", [Self.resolvedImage(1, "a.png", nil)])
        #expect(input?.arrayValue?.last == .object(["type": .string("localImage"), "path": .string("/s/sha/a.png")]))
    }

    @Test func anInlinePreparedImageIsNamedByPathInTheText() throws {
        // Bytes prepared for another provider can't ride a `localImage`: the path goes in the text.
        let inline = Self.resolvedImage(1, "a.png", .inline(mediaType: "image/png", data: Data([1])))
        let input = try attachmentInput("[Image #1]", [inline])
        #expect(input == .array([.object(["type": .string("text"), "text": .string("[Image #1: /s/sha/a.png]")])]))
        // A typed `[File #n]` keeps its word.
        let asFile = try attachmentInput("x [File #1]", [Self.resolvedImage(1, "a.png", .unavailable)])
        #expect(asFile == .array([.object(["type": .string("text"), "text": .string("x [File #1: /s/sha/a.png]")])]))
    }

    @Test func aPromptWithoutAttachmentsKeepsASingleTextItem() throws {
        #expect(try attachmentInput("hi", []) == .array([.object(["type": .string("text"), "text": .string("hi")])]))
    }

    @Test(arguments: [
        ("read-only", "on-request", "read-only", "readOnly"),
        ("auto", "on-request", "workspace-write", "workspaceWrite"),
        ("full-access", "never", "danger-full-access", "dangerFullAccess"),
        // Unknown and Claude-valued modes (from a global `agent.permissionMode`) are `auto`.
        ("default", "on-request", "workspace-write", "workspaceWrite"),
        ("bypassPermissions", "on-request", "workspace-write", "workspaceWrite"),
        ("plan", "on-request", "workspace-write", "workspaceWrite"),
        ("", "on-request", "workspace-write", "workspaceWrite"),
    ])
    func permissionModesMapToApprovalPolicyAndSandbox(mode: String, policy: String, sandbox: String, sandboxType: String) async throws {
        let settings = AgentSettings(permissionMode: mode)
        let prompt = try Replay.json(CodexConnection().prompt(TurnRequest(text: "x", settings: settings, requestID: "r")))
        #expect(prompt["params"]?["approvalPolicy"] == .string(policy))
        #expect(prompt["params"]?["sandboxPolicy"] == .object(["type": .string(sandboxType)]))
        let steps = await CodexConnection().handshake(HandshakeContext(.new(id: nil), settings: settings, workspace: URL(fileURLWithPath: "/w"))) { "r" }
        guard case let .request(start, _, _) = steps.last else { Issue.record("no thread/start"); return }
        #expect(try Replay.json(start.message)["params"]?["sandbox"] == .string(sandbox))
        #expect(try Replay.json(start.message)["params"]?["approvalPolicy"] == .string(policy))
        #expect(CodexPermissions.resolve(mode).approvalPolicy == policy)
    }

    @Test func aPromptWithoutSettingsIsAutoAndNamesNoModelOrEffort() throws {
        let prompt = try Replay.json(CodexConnection().prompt(TurnRequest(text: "x", settings: nil, requestID: "r")))
        #expect(prompt["params"]?["approvalPolicy"] == .string("on-request"))
        #expect(prompt["params"]?["model"] == nil)
        #expect(prompt["params"]?["effort"] == nil)
        #expect(prompt["params"]?["threadId"] == .string(""), "no thread yet: Codex refuses the turn, which fails it")
    }

    @Test(arguments: ["claude-opus-4-1", "Claude-Sonnet-4", "opus", "sonnet", "haiku", "default", "sonnet[1m]", "  ", ""])
    func aClaudeModelIsLeftOut(model: String) throws {
        let prompt = try Replay.json(CodexConnection().prompt(TurnRequest(text: "x", settings: AgentSettings(model: model), requestID: "r")))
        #expect(prompt["params"]?["model"] == nil)
        #expect(CodexSettings.model(model) == nil)
    }

    @Test func aCodexModelIsKept() {
        #expect(CodexSettings.model("gpt-6.1-sol") == "gpt-6.1-sol")
        #expect(CodexSettings.effort(" ") == nil)
        #expect(CodexSettings.effort("xhigh") == "xhigh")
    }

    @Test func aThreadReportsAModeOnlyForOneOfPercolatorsCombinations() {
        #expect(CodexPermissions.mode(approvalPolicy: "on-request", sandboxType: "readOnly") == "read-only")
        #expect(CodexPermissions.mode(approvalPolicy: "on-request", sandboxType: "workspaceWrite") == "auto")
        #expect(CodexPermissions.mode(approvalPolicy: "never", sandboxType: "dangerFullAccess") == "full-access")
        #expect(CodexPermissions.mode(approvalPolicy: "never", sandboxType: "workspaceWrite") == nil)
        #expect(CodexPermissions.mode(approvalPolicy: nil, sandboxType: nil) == nil)
        #expect(CodexPermissions.all.map(\.mode) == CodexProvider.modes.map(\.value))
    }

    @Test func serverRequestKeysRoundTrip() {
        for raw: JSONValue in [.number(0), .number(41), .string("abc"), .string("codex-1")] {
            let key = CodexWire.key(forRawID: raw)
            #expect(key.flatMap(CodexWire.rawID(fromKey:)) == raw)
        }
        #expect(CodexWire.key(forRawID: .number(1.5)) == nil)
        #expect(CodexWire.key(forRawID: .bool(true)) == nil)
        #expect(CodexWire.rawID(fromKey: "percolator-ctl-1") == nil)
    }

    @Test func aHugeToolInputIsCapped() {
        var connection = CodexConnection()
        let big = String(repeating: "x", count: ToolResult.maxContentLength + 10)
        let item: JSONValue = .object([
            "type": .string("commandExecution"), "id": .string("c"), "command": .string(big), "cwd": .string("/w"), "status": .string("inProgress"),
            "commandActions": .array([]),
        ])
        let line = CodexWire.line(.object(["method": .string("item/started"), "params": .object(["item": item, "threadId": .string("t"), "turnId": .string("u"), "startedAtMs": .number(1)])]))
        let use = Self.toolUses(Replay.events(connection.decode(line: line))).first
        #expect(use?.input["command"]?.stringValue?.hasSuffix("[truncated 10 characters]") == true)
    }
}
