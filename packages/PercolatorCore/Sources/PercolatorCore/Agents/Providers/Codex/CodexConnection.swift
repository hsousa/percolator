import Foundation
import PercolatorProtocol
import Synchronization

/// `codex app-server`'s JSON-RPC as a `ProviderConnection`: one per app-server process.
///
/// Handshake: `initialize` (awaited), the `initialized` notification, then `thread/start`, or `thread/resume
/// {excludeTurns}` falling back to `thread/start` when Codex can't continue the thread (awaited: the answer names the
/// thread, `ParsedResponse.threadReady`). A prompt is a `turn/start` carrying the turn's settings (`settingsPerTurn`),
/// answered under its request id (`answersPrompts`). Items stream as `item/started`/`item/completed` and map through
/// `CodexItemMapper`; approvals are server requests answered with `{decision}` under the server's own id.
///
/// What spans lines (the thread and turn ids, the tool rows still open, the last turn's auth failure) lives in a
/// `Mutex`-boxed state shared by every copy of the connection, so the non-mutating encoders (`prompt`, `interrupt`,
/// `respond`) read what `decode` saw.
struct CodexConnection: ProviderConnection {
    let state = CodexConnectionState()

    /// Settings ride on every turn, Codex answers each prompt; no background tasks or questions (#223).
    var capabilities: ProviderCapabilities {
        ProviderCapabilities(liveSettings: false, backgroundTasks: false, askQuestion: false, settingsPerTurn: true, answersPrompts: true)
    }

    var displayName: String { "Codex" }

    /// How long `thread/start` and `thread/resume` may take by default (a resume loads the thread from disk).
    static let defaultThreadTimeout: Duration = .seconds(30)

    /// How long this connection's `thread/start` and `thread/resume` may take (a seam for tests).
    let threadTimeout: Duration

    init(threadTimeout: Duration = Self.defaultThreadTimeout) {
        self.threadTimeout = threadTimeout
    }

    // MARK: Encoding

    func handshake(_ context: HandshakeContext, newRequestID: () async -> String) async -> [HandshakeStep] {
        let initializeID = await newRequestID()
        let clientInfo: JSONValue = .object([
            "name": .string("percolator"), "title": .string("Percolator"), "version": .string(PercolatorCoreVersion.current),
        ])
        var steps: [HandshakeStep] = [
            .request(
                HandshakeRequest(
                    kind: .initialize, requestID: initializeID,
                    message: CodexWire.request(id: initializeID, method: CodexWire.initialize, params: ["clientInfo": clientInfo])
                ),
                awaited: true, timeout: nil
            ),
            .notify(CodexWire.notification(method: CodexWire.initialized)),
        ]
        let permissions = CodexPermissions.resolve(context.settings?.permissionMode)
        var start: [String: JSONValue] = [
            "cwd": .string(context.workspace.path), "sandbox": .string(permissions.sandbox), "approvalPolicy": .string(permissions.approvalPolicy),
            "approvalsReviewer": .string(CodexWire.approvalsReviewer),
        ]
        if let model = CodexSettings.model(context.settings?.model) { start["model"] = .string(model) }
        if context.resume, let threadID = context.conversationID, isValidConversationID(threadID) {
            let resumeID = await newRequestID()
            let startID = await newRequestID()
            let resume = HandshakeRequest(
                kind: .threadResume, requestID: resumeID,
                message: CodexWire.request(
                    id: resumeID, method: CodexWire.threadResume,
                    params: ["threadId": .string(threadID), "excludeTurns": .bool(true), "approvalsReviewer": .string(CodexWire.approvalsReviewer)]
                )
            )
            let fresh = HandshakeRequest(kind: .threadStart, requestID: startID, message: CodexWire.request(id: startID, method: CodexWire.threadStart, params: start))
            steps.append(.fallback(resume, otherwise: fresh, timeout: threadTimeout))
        } else {
            let startID = await newRequestID()
            steps.append(.request(
                HandshakeRequest(kind: .threadStart, requestID: startID, message: CodexWire.request(id: startID, method: CodexWire.threadStart, params: start)),
                awaited: true, timeout: threadTimeout
            ))
        }
        return steps
    }

    /// `turn/start` on the current thread with the turn's model (a Claude one is left out), effort and the mode's approval
    /// policy and sandbox (an unknown or Claude mode is `auto`), approvals reviewed by the person
    /// (`CodexWire.approvalsReviewer`); reasoning summaries are asked for. The model and effort sent become what the
    /// turn's `sessionStarted` reports (the thread's own defaults only stand while nothing is picked).
    func prompt(_ turn: TurnRequest) -> Data {
        let permissions = CodexPermissions.resolve(turn.settings?.permissionMode)
        let model = CodexSettings.model(turn.settings?.model)
        let effort = CodexSettings.effort(turn.settings?.effort)
        let threadID = state.lock.withLock { fields -> String in
            fields.authFailure = false
            if let model { fields.model = model }
            if let effort { fields.effort = effort }
            fields.mode = permissions.mode
            return fields.threadID ?? ""
        }
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "input": .array(Self.input(turn)),
            "summary": .string("auto"),
            "approvalPolicy": .string(permissions.approvalPolicy),
            "approvalsReviewer": .string(CodexWire.approvalsReviewer),
            "sandboxPolicy": .object(["type": .string(permissions.sandboxPolicyType)]),
        ]
        if let model { params["model"] = .string(model) }
        if let effort { params["effort"] = .string(effort) }
        return CodexWire.request(id: turn.requestID, method: CodexWire.turnStart, params: params)
    }

    /// `turn/steer` on the running turn, answered under the turn's request id; nil before Codex named the turn or after it
    /// ended. Codex has the message in the thread once it answers, whatever becomes of the turn.
    func delivery(_ turn: TurnRequest) -> Data? {
        let ids = state.lock.withLock { ($0.threadID, $0.turnID) }
        guard let threadID = ids.0, let turnID = ids.1 else { return nil }
        return CodexWire.request(id: turn.requestID, method: CodexWire.turnSteer, params: [
            "threadId": .string(threadID), "expectedTurnId": .string(turnID), "input": .array(Self.input(turn)),
        ])
    }

    /// Codex names no capability: assumed until it says it doesn't know the request (`lacksDeliveries`).
    func takesDeliveries(initialized response: ProviderResponse) -> Bool { true }

    func lacksDeliveries(_ failure: ProviderFailure) -> Bool {
        failure.refused && failure.message.contains("unknown variant `\(CodexWire.turnSteer)`")
    }

    /// `turn/start`'s `input`: the turn's text, or with attachments its `parts` in order as `text` and `localImage{path}`
    /// items (an image that couldn't be prepared is named by its path in the text).
    static func input(_ turn: TurnRequest) -> [JSONValue] {
        guard !turn.attachments.isEmpty else { return [.object(["type": .string("text"), "text": .string(turn.plainText)])] }
        var input: [JSONValue] = []
        func appendText(_ text: String) {
            guard !text.isEmpty else { return }
            if case .object(var last)? = input.last, last["type"] == .string("text"), case .string(let previous)? = last["text"] {
                last["text"] = .string(previous + text)
                input[input.count - 1] = .object(last)
            } else {
                input.append(.object(["type": .string("text"), "text": .string(text)]))
            }
        }
        let parts = PromptSegments.namingUnsent(turn.parts) {
            switch $0.image {
            case .file?, nil: true
            case .unavailable?, .inline?: false
            }
        }
        for part in parts {
            switch part {
            case .text(let text):
                appendText(text)
            case .image(let attachment):
                let path = if case .file(let url)? = attachment.image { url.path } else { attachment.path.path }
                input.append(.object(["type": .string("localImage"), "path": .string(path)]))
            }
        }
        return input
    }

    /// `turn/interrupt` for the running turn, under a fresh id nobody awaits. Nothing (empty) before Codex named the turn
    /// (its `turn/start` answer or `turn/started`), which is only the moment right after the prompt is written.
    func interrupt() -> Data {
        let ids = state.lock.withLock { ($0.threadID, $0.turnID) }
        guard let threadID = ids.0, let turnID = ids.1 else { return Data() }
        return CodexWire.request(
            id: "percolator-\(UUID().uuidString.lowercased())", method: CodexWire.turnInterrupt,
            params: ["threadId": .string(threadID), "turnId": .string(turnID)]
        )
    }

    /// `{decision: "accept"}` or `{decision: "decline"}` under the request's own id; an MCP tool approval (an elicitation)
    /// gets `{action: "accept", content: {}}` or `{action: "decline"}`. An answer to a question (Codex's questions are off,
    /// `askQuestion`) declines.
    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data {
        let allowed = if case .allow = decision { true } else { false }
        if state.lock.withLock({ $0.elicitations.remove(requestID) != nil }) {
            let result: JSONValue = allowed
                ? .object(["action": .string("accept"), "content": .object([:])])
                : .object(["action": .string("decline")])
            return CodexWire.response(id: rawID(requestID), result: result)
        }
        return CodexWire.response(id: rawID(requestID), result: .object(["decision": .string(allowed ? "accept" : "decline")]))
    }

    /// A JSON-RPC "method not found" error under the request's own id, so Codex never waits on a request Percolator
    /// doesn't handle; an elicitation Percolator can't show (a form asking for data, a URL) is cancelled instead.
    func rejectUnsupported(requestID: String, message: String) -> Data {
        if state.lock.withLock({ $0.elicitations.remove(requestID) != nil }) {
            return CodexWire.response(id: rawID(requestID), result: .object(["action": .string("cancel")]))
        }
        return CodexWire.error(id: rawID(requestID), code: CodexWire.methodNotFound, message: message)
    }

    /// Codex runs no background tasks Percolator can stop (`backgroundTasks` is off): nothing is sent.
    func stopTask(id: String) -> Data { Data() }

    /// Settings ride on the next turn (`settingsPerTurn`), so nothing applies to the running process.
    func setting(_ change: ProviderSettingChange, requestID: String) -> Data? { nil }

    private func rawID(_ key: String) -> JSONValue {
        CodexWire.rawID(fromKey: key) ?? .string(key)
    }

    // MARK: Answers

    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse {
        switch kind {
        case .threadStart, .threadResume:
            let thread = Self.thread(from: response)
            return .threadReady(id: thread.id ?? "", model: thread.model, effort: thread.effort, permissionMode: thread.mode)
        case .initialize, .getSettings, .setModel, .setEffort, .setPermissionMode, .modelList:
            // Codex's `initialize` names no models, plan or mode (the catalog comes from `model/list`, #224's probe task).
            return .acknowledged
        }
    }

    /// What a `thread/start` or `thread/resume` answer says about its thread (nil fields: it doesn't say).
    struct ThreadReport: Equatable {
        var id: String?
        var model: String?
        var effort: String?
        /// The Percolator mode its approval policy and sandbox amount to (`CodexPermissions.mode`).
        var mode: String?
        var cwd: String?
    }

    static func thread(from result: JSONValue) -> ThreadReport {
        let thread = result["thread"]
        return ThreadReport(
            id: thread?["id"]?.stringValue,
            model: result["model"]?.stringValue ?? thread?["model"]?.stringValue,
            effort: result["reasoningEffort"]?.stringValue ?? thread?["reasoningEffort"]?.stringValue,
            mode: CodexPermissions.mode(approvalPolicy: result["approvalPolicy"]?.stringValue, sandboxType: result["sandbox"]?["type"]?.stringValue),
            cwd: result["cwd"]?.stringValue ?? thread?["cwd"]?.stringValue
        )
    }

    // MARK: Validation

    func isValidConversationID(_ id: String) -> Bool { CodexProvider.isValidConversationID(id) }

    /// True for the turn that just failed on a 401 (a non-retrying `error` or the failed turn's own error said so), or a
    /// text naming one.
    func isAuthFailure(resultText: String) -> Bool {
        state.lock.withLock { $0.authFailure } || Self.namesUnauthorized(resultText)
    }

    func isAuthFailure(stderr: String) -> Bool { Self.namesUnauthorized(stderr) }

    var hasAccountCheck: Bool { true }

    /// `account/read` (no token refresh) on the agent's own app-server, before each turn on a stored account.
    func accountCheck(requestID: String) -> Data? {
        CodexWire.request(id: requestID, method: CodexWire.accountRead, params: CodexAccountClient.readParams())
    }

    /// `account: null` (or none): the account's `CODEX_HOME` holds no login.
    func accountCheckSaysSignedOut(_ response: ProviderResponse) -> Bool {
        CodexAccountClient.info(from: response) == .signedOut
    }

    private static func namesUnauthorized(_ text: String) -> Bool {
        text.contains("401 Unauthorized")
    }

    // MARK: Decoding

    mutating func decode(line: Data) -> [ProviderOutput] {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: line), json.objectValue != nil else {
            return [.event(.unrecognized(.string(String(decoding: line.prefix(4096), as: UTF8.self))))]
        }
        let id = json["id"].flatMap { $0 == .null ? nil : $0 }
        switch (json["method"]?.stringValue, id) {
        case let (method?, id?):
            return serverRequest(method, id: id, params: json["params"] ?? .null, json: json)
        case let (method?, nil):
            return notification(method, params: json["params"] ?? .null, json: json)
        case let (nil, id?) where json["result"] != nil || json["error"] != nil:
            return response(id: id, json: json)
        default:
            return [.event(.unrecognized(CodexWire.capped(json)))]
        }
    }

    /// The answer to one of the daemon's requests (string ids; a number isn't the daemon's and is dropped). A thread or
    /// turn it names is kept first, so the prompt and an interrupt that follow can use them.
    private func response(id: JSONValue, json: JSONValue) -> [ProviderOutput] {
        guard let requestID = id.stringValue else { return [] }
        if let error = json["error"] {
            let message = error["message"]?.stringValue ?? "Codex refused the request"
            // Codex refused it (a resume it can't continue falls back on this, `HandshakeStep.fallback`), except while
            // another process writes the thread: a new thread then would fork the conversation, so the launch fails.
            let failure = ProviderFailure(message: message, refused: true, conflict: CodexWire.isWriterConflict(message))
            return [.controlResponse(requestID: requestID, result: .failure(failure))]
        }
        let result = json["result"] ?? .null
        let thread = Self.thread(from: result)
        state.lock.withLock { fields in
            if let threadID = thread.id {
                fields.threadID = threadID
                fields.model = thread.model ?? fields.model
                fields.effort = thread.effort ?? fields.effort
                fields.mode = thread.mode ?? fields.mode
                fields.cwd = thread.cwd ?? fields.cwd
            }
            if let turnID = result["turn"]?["id"]?.stringValue { fields.turnID = turnID }
        }
        return [.controlResponse(requestID: requestID, result: .success(result))]
    }

    private func serverRequest(_ method: String, id: JSONValue, params: JSONValue, json: JSONValue) -> [ProviderOutput] {
        guard let key = CodexWire.key(forRawID: id) else { return [.event(.unrecognized(CodexWire.capped(json)))] }
        switch method {
        case CodexWire.commandApproval:
            var input: [String: JSONValue] = [:]
            for field in ["command", "cwd", "reason"] {
                if let value = params[field], value != .null { input[field] = value }
            }
            let actions = (params["commandActions"]?.arrayValue ?? []).compactMap { $0["command"]?.stringValue }
            if !actions.isEmpty { input["commandActions"] = .array(actions.map(JSONValue.string)) }
            return [permission(key: key, toolName: "commandExecution", params: params, input: .object(input))]
        case CodexWire.fileChangeApproval:
            // The request names only the item; its changes came with `item/started`.
            let itemID = params["itemId"]?.stringValue ?? ""
            var input = state.lock.withLock { $0.toolInputs[itemID] }?.objectValue ?? [:]
            for field in ["reason", "grantRoot"] {
                if let value = params[field], value != .null { input[field] = value }
            }
            return [permission(key: key, toolName: "fileChange", params: params, input: .object(input))]
        case CodexWire.mcpElicitation:
            return elicitation(key: key, params: params)
        default:
            return [.unsupportedControlRequest(id: key, subtype: method)]
        }
    }

    /// An MCP server's elicitation (#1288). Asking to run an MCP tool (`_meta.codex_approval_kind` `mcp_tool_call`) becomes
    /// the person's permission card for the `mcpToolCall` row it belongs to: the request names no item, so the row is the
    /// newest open one of that server whose arguments equal `_meta.tool_params` (or that server's only open row when Codex
    /// sends none); no match, no row (never another call's). Server, tool, arguments, and Codex's message as the reason.
    /// Any other elicitation (a server asking for data, or to open a URL) is cancelled with a notice saying so:
    /// Percolator has no form for it.
    private func elicitation(key: String, params: JSONValue) -> [ProviderOutput] {
        let meta = params["_meta"]
        let message = params["message"]?.stringValue
        state.lock.withLock { _ = $0.elicitations.insert(key) }
        guard meta?["codex_approval_kind"]?.stringValue == CodexWire.mcpToolCallApprovalKind else {
            let server = params["serverName"]?.stringValue ?? "An MCP server"
            let text = "\(server) asked for input Percolator can't show, so it was cancelled" + (message.map { ": \($0)" } ?? ".")
            return [
                .event(.notice(AgentNotice(level: .warning, text: ProviderText.capped(text)))),
                .unsupportedControlRequest(id: key, subtype: CodexWire.mcpElicitation),
            ]
        }
        let arguments = meta?["tool_params"].flatMap { $0 == .null ? nil : $0 }
        let row = state.lock.withLock { fields -> (id: String, input: JSONValue)? in
            let server = params["serverName"]?.stringValue
            let calls = fields.openTools.reversed()
                .compactMap { id in fields.toolInputs[id].map { (id: id, input: $0) } }
                .filter { $0.input["tool"] != nil && $0.input["server"]?.stringValue == server }
            guard let arguments else { return calls.count == 1 ? calls.first : nil }
            return calls.first { $0.input["arguments"] == arguments }
        }
        var input = row?.input.objectValue ?? [:]
        if input["server"] == nil, let server = params["serverName"] { input["server"] = server }
        if input["arguments"] == nil, let arguments { input["arguments"] = arguments }
        return [.permission(PermissionRequest(
            id: key, toolName: "mcpToolCall", toolUseID: row?.id, input: CodexWire.capped(.object(input)),
            description: message.map { CodexWire.truncated($0).0 }, questions: nil
        ), fullInput: .object(input))]
    }

    private func permission(key: String, toolName: String, params: JSONValue, input: JSONValue) -> ProviderOutput {
        .permission(PermissionRequest(
            id: key, toolName: toolName, toolUseID: params["itemId"]?.stringValue, input: CodexWire.capped(input),
            description: params["reason"]?.stringValue.map { CodexWire.truncated($0).0 }, questions: nil
        ), fullInput: input)
    }

    private func notification(_ method: String, params: JSONValue, json: JSONValue) -> [ProviderOutput] {
        if CodexWire.ignoredNotifications.contains(method) { return [] }
        switch method {
        case "turn/started":
            return turnStarted(params)
        case "turn/completed":
            return turnCompleted(params)
        case "item/started":
            return itemStarted(params["item"] ?? .null)
        case "item/completed":
            return itemCompleted(params["item"] ?? .null, completedAtMs: params["completedAtMs"]?.doubleValue)
        case "item/agentMessage/delta":
            return delta(params, kind: .text)
        case "item/reasoning/summaryTextDelta":
            return delta(params, kind: .thinking)
        case "item/reasoning/summaryPartAdded":
            // A later summary part starts a new paragraph of the same thinking block.
            guard (params["summaryIndex"]?.intValue ?? 0) > 0, let itemID = params["itemId"]?.stringValue,
                  state.lock.withLock({ $0.streamed.contains(itemID) }) else { return [] }
            return [.event(.blockDelta(BlockDelta(messageID: itemID, index: 0, kind: .thinking, text: "\n\n")))]
        case "thread/tokenUsage/updated":
            return tokenUsage(params["tokenUsage"] ?? .null)
        case "account/rateLimits/updated":
            return rateLimits(params["rateLimits"] ?? .null)
        case "error":
            return error(params, json: json)
        case CodexWire.accountLoginCompleted:
            // Another app-server's sign-in (`CodexAccountLogin` reads its own); nothing for the agent's conversation.
            return []
        case "serverRequest/resolved":
            guard let raw = params["requestId"], let key = CodexWire.key(forRawID: raw) else { return [] }
            // Answered or withdrawn: Codex takes no answer to it now, so an elicitation's shape is no longer needed.
            state.lock.withLock { _ = $0.elicitations.remove(key) }
            return [.controlCancelled(requestID: key)]
        case "warning", "guardianWarning", "configWarning", "deprecationNotice":
            if let notice = CodexWire.notice(method: method, params: params) {
                return isRepeatedConfigWarning(method, notice.text) ? [] : [.event(.notice(notice))]
            }
            // Nothing to show: a warning stays quiet as before; a deprecation without a summary is shown raw.
            return method == "deprecationNotice" ? [.event(.unrecognized(CodexWire.capped(json)))] : []
        default:
            return [.event(.unrecognized(CodexWire.capped(json)))]
        }
    }

    /// Codex reports a config warning at `initialize` (`configWarning`) and again, word for word, as the thread's
    /// `warning`: only the first is shown. Other warnings may legitimately repeat.
    private func isRepeatedConfigWarning(_ method: String, _ text: String) -> Bool {
        state.lock.withLock { fields in
            if method == "configWarning" { return !fields.configWarnings.insert(text).inserted }
            return method == "warning" && fields.configWarnings.contains(text)
        }
    }

    private func turnStarted(_ params: JSONValue) -> [ProviderOutput] {
        let info = state.lock.withLock { fields -> AgentSessionInfo? in
            if let turnID = params["turn"]?["id"]?.stringValue { fields.turnID = turnID }
            fields.lastError = nil
            fields.lastAgentText = nil
            guard let threadID = params["threadId"]?.stringValue ?? fields.threadID else { return nil }
            fields.threadID = threadID
            return AgentSessionInfo(
                conversationID: threadID, model: fields.model, cwd: fields.cwd, permissionMode: fields.mode, slashCommands: [],
                agentVersion: nil, effort: fields.effort
            )
        }
        return info.map { [.event(.sessionStarted($0))] } ?? []
    }

    /// The turn's end: still-open tool rows are closed first (Codex sends no `item/completed` for an item cut off by an
    /// interrupt or a failure; their inputs and any text still streaming go with the turn), a usage limit is reported
    /// before the result, and the result says how it ended.
    private func turnCompleted(_ params: JSONValue) -> [ProviderOutput] {
        let turn = params["turn"] ?? .null
        let status = turn["status"]?.stringValue
        let error = turn["error"].flatMap { $0 == .null ? nil : $0 }
        let (open, lastError, finalText, limit, modelNotFound) = state.lock.withLock { fields in
            let open = fields.openTools
            fields.openTools = []
            fields.toolInputs = [:]
            fields.streamed = []
            fields.turnID = nil
            if status == "failed", let error = error ?? fields.lastError, Self.isUnauthorized(error) { fields.authFailure = true }
            let limit = (error ?? fields.lastError).flatMap { error -> AgentLimit? in
                guard Self.isUsageLimit(error) else { return nil }
                // A plan's usage ran out with no full window seen (#1504): the fullest one is it, so it gets a reset time.
                let fullest = error["codexErrorInfo"]?.stringValue == "usageLimitExceeded"
                    ? Self.fullestWindowLimit(fiveHour: fields.fiveHour, sevenDay: fields.sevenDay) : nil
                return fields.limit ?? fullest ?? AgentLimit(kind: .other)
            }
            let modelNotFound = status == "failed" && (error ?? fields.lastError).map(Self.isModelNotFound) == true
            return (open, fields.lastError, fields.lastAgentText, limit, modelNotFound)
        }
        var outputs: [ProviderOutput] = open.map { .event(.toolResult(CodexItemMapper.unfinished(toolUseID: $0, reason: .turnEnded(status: status)))) }
        var result = CodexItemMapper.turnResult(
            status: status, durationMs: turn["durationMs"]?.intValue, finalText: finalText,
            errorMessage: error?["message"]?.stringValue ?? lastError?["message"]?.stringValue
        )
        if let limit, result.isError {
            outputs.append(.event(.limitReached(limit)))
            result.hitLimit = true  // #1079: shown as a past limit, never an error, once it clears
        }
        if modelNotFound { outputs.append(.modelUnavailable) }
        outputs.append(.event(.turnCompleted(result)))
        return outputs
    }

    /// The process ended mid-turn: no `turn/completed` will close the tool rows still open, so they close here, saying
    /// why, and the turn's state is dropped.
    mutating func processEnded(stopped: Bool) -> [AgentEvent] {
        let open = state.lock.withLock { fields in
            defer {
                fields.openTools = []
                fields.toolInputs = [:]
                fields.elicitations = []
                fields.streamed = []
                fields.turnID = nil
            }
            return fields.openTools
        }
        let reason: CodexItemMapper.UnfinishedReason = stopped ? .stopped : .exited
        return open.map { .toolResult(CodexItemMapper.unfinished(toolUseID: $0, reason: reason)) }
    }

    private func itemStarted(_ item: JSONValue) -> [ProviderOutput] {
        guard let toolUse = CodexItemMapper.toolUse(item) else { return [] }
        state.lock.withLock { fields in
            if !fields.openTools.contains(toolUse.id) { fields.openTools.append(toolUse.id) }
            fields.toolInputs[toolUse.id] = CodexItemMapper.input(of: item, type: toolUse.name)
        }
        return [.event(.assistantBlocks(AssistantBlocks(messageID: toolUse.id, parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(toolUse)])))]
    }

    private func itemCompleted(_ item: JSONValue, completedAtMs: Double?) -> [ProviderOutput] {
        let sentAt = completedAtMs.map { Date(timeIntervalSince1970: $0 / 1000) }
        guard let kind = CodexItemMapper.kind(of: item), let id = item["id"]?.stringValue else {
            return [.event(.unrecognized(CodexWire.capped(item)))]
        }
        switch kind {
        case .userMessage:
            // The runner already showed the prompt as it was sent.
            return []
        case .agentMessage, .reasoning:
            let streamed = state.lock.withLock { fields in
                if kind == .agentMessage { fields.lastAgentText = CodexItemMapper.agentText(item) }
                return fields.streamed.remove(id) != nil
            }
            if let blocks = CodexItemMapper.finalBlocks(item, sentAt: sentAt) { return [.event(.assistantBlocks(blocks))] }
            // Nothing to show, but a streamed block is replaced by its (empty) final form rather than left half-done.
            guard streamed else { return [] }
            let empty: ContentBlock = kind == .agentMessage ? .text("") : .thinking("")
            return [.event(.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [empty], sentAt: sentAt)))]
        case .tool:
            guard let events = CodexItemMapper.toolEvents(item, sentAt: sentAt) else { return [] }
            state.lock.withLock { fields in
                fields.openTools.removeAll { $0 == id }
                fields.toolInputs[id] = nil
            }
            return events.map { .event($0) }
        }
    }

    private func delta(_ params: JSONValue, kind: BlockDelta.Kind) -> [ProviderOutput] {
        guard let itemID = params["itemId"]?.stringValue, let text = params["delta"]?.stringValue else { return [] }
        state.lock.withLock { _ = $0.streamed.insert(itemID) }
        return [.event(.blockDelta(BlockDelta(messageID: itemID, index: 0, kind: kind, text: text)))]
    }

    /// The context the last request held (`last.totalTokens`) and the model's window.
    private func tokenUsage(_ usage: JSONValue) -> [ProviderOutput] {
        var outputs: [ProviderOutput] = []
        if let used = usage["last"]?["totalTokens"]?.intValue { outputs.append(.contextUsage(usedTokens: used)) }
        if let window = usage["modelContextWindow"]?.intValue, window > 0 {
            outputs.append(.contextWindow(window, model: state.lock.withLock { $0.model }))
        }
        return outputs
    }

    /// Codex's windows: `primary` (300 min) is the five-hour slot, `secondary` (10080 min) the weekly one. A snapshot that
    /// says a limit was reached (`rateLimitReachedType`) also reports the limit, on the window that is full, but only when
    /// it differs from the last snapshot's (Codex sends one after every request; a limit isn't news twice).
    private func rateLimits(_ snapshot: JSONValue) -> [ProviderOutput] {
        let (primary, secondary) = Self.usageWindows(snapshot)
        var outputs: [ProviderOutput] = []
        if primary != nil || secondary != nil { outputs.append(.usageWindows(fiveHour: primary, sevenDay: secondary)) }
        let reached = snapshot["rateLimitReachedType"]?.stringValue
        let full = { (window: UsageWindow?) in (window?.utilization ?? 0) >= 1 }
        let (limit, changed) = state.lock.withLock { fields in
            fields.fiveHour = primary ?? fields.fiveHour
            fields.sevenDay = secondary ?? fields.sevenDay
            let limit: AgentLimit? = if full(primary) {
                AgentLimit(kind: .session, resetsAt: primary?.resetsAt)
            } else if full(secondary) {
                AgentLimit(kind: .weekly, resetsAt: secondary?.resetsAt)
            } else if reached == "rate_limit_reached" {
                Self.fullestWindowLimit(fiveHour: fields.fiveHour, sevenDay: fields.sevenDay) ?? AgentLimit(kind: .other)
            } else if reached != nil {
                AgentLimit(kind: .other)
            } else {
                nil
            }
            defer { fields.limit = limit }
            return (limit, fields.limit != limit)
        }
        if let limit, changed { outputs.append(.event(.limitReached(limit))) }
        return outputs
    }

    /// A rate limit snapshot's windows as (five-hour, weekly), by each window's `windowDurationMins` (300, 10080): a lone
    /// weekly window in the `primary` slot is the weekly one. A window of any other or unreported length keeps its slot
    /// (`primary` five-hour, `secondary` weekly); where two claim a slot the first (`primary`) wins. Shared with
    /// `CodexAccountClient.rateLimits()`.
    static func usageWindows(_ snapshot: JSONValue) -> (fiveHour: UsageWindow?, sevenDay: UsageWindow?) {
        var fiveHour: UsageWindow?
        var sevenDay: UsageWindow?
        for (slot, defaultMinutes) in [("primary", 300), ("secondary", 10_080)] {
            guard let window = window(snapshot[slot], defaultMinutes: defaultMinutes) else { continue }
            let weekly = window.durationMinutes == 10_080 || (window.durationMinutes != 300 && defaultMinutes == 10_080)
            if weekly {
                sevenDay = sevenDay ?? window
            } else {
                fiveHour = fiveHour ?? window
            }
        }
        return (fiveHour, sevenDay)
    }

    private static func window(_ value: JSONValue?, defaultMinutes: Int) -> UsageWindow? {
        guard let used = value?["usedPercent"]?.doubleValue else { return nil }
        return UsageWindow(
            utilization: min(max(used / 100, 0), 1),
            resetsAt: value?["resetsAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
            durationMinutes: value?["windowDurationMins"]?.intValue ?? defaultMinutes
        )
    }

    /// An `error` notification. A retry notice (`willRetry: true`) is Codex reconnecting and shows nothing; a final one
    /// is kept for the turn's end (its 401 marks an auth failure). Outside a turn it shows as unrecognized.
    private func error(_ params: JSONValue, json: JSONValue) -> [ProviderOutput] {
        guard params["willRetry"]?.boolValue != true else { return [] }
        let error = params["error"] ?? .null
        let inTurn = state.lock.withLock { fields in
            fields.lastError = error
            if Self.isUnauthorized(error) { fields.authFailure = true }
            return fields.turnID != nil
        }
        return inTurn ? [] : [.event(.unrecognized(CodexWire.capped(json)))]
    }

    /// Whether a `TurnError` says the login isn't valid: `codexErrorInfo` `unauthorized`, or an HTTP status 401 under any
    /// of its variants (`httpConnectionFailed`, `responseStreamDisconnected`, …).
    static func isUnauthorized(_ error: JSONValue) -> Bool {
        guard let info = error["codexErrorInfo"] else { return false }
        if info.stringValue == "unauthorized" { return true }
        return (info.objectValue ?? [:]).values.contains { $0["httpStatusCode"]?.intValue == 401 }
    }

    /// Whether a `TurnError` says the turn's model isn't found (#814): `codexErrorInfo` `modelNotFound` only.
    static func isModelNotFound(_ error: JSONValue) -> Bool {
        error["codexErrorInfo"]?.stringValue == "modelNotFound"
    }

    /// A plan limit Codex reports with no window reading 100% (#1504: `usedPercent` rounds, or the snapshot is sparse) is
    /// on the fullest window seen, the five-hour one on a tie, with its reset time so it is resumed at the reset. Nil
    /// without a window.
    static func fullestWindowLimit(fiveHour: UsageWindow?, sevenDay: UsageWindow?) -> AgentLimit? {
        switch (fiveHour, sevenDay) {
        case let (five?, seven?) where seven.utilization > five.utilization: AgentLimit(kind: .weekly, resetsAt: seven.resetsAt)
        case let (five?, _): AgentLimit(kind: .session, resetsAt: five.resetsAt)
        case let (nil, seven?): AgentLimit(kind: .weekly, resetsAt: seven.resetsAt)
        case (nil, nil): nil
        }
    }

    /// Whether a `TurnError` says the account ran out of usage.
    static func isUsageLimit(_ error: JSONValue) -> Bool {
        ["usageLimitExceeded", "rateLimitExceeded"].contains(error["codexErrorInfo"]?.stringValue ?? "")
    }
}

/// What a `CodexConnection` learned so far, behind a lock (the connection's encoders aren't mutating).
final class CodexConnectionState: Sendable {
    struct Fields {
        var threadID: String?
        /// The running turn (from the `turn/start` answer or `turn/started`), cleared when it completes.
        var turnID: String?
        var model: String?
        var effort: String?
        var mode: String?
        var cwd: String?
        /// Tool rows started and not completed, in start order.
        var openTools: [String] = []
        /// The input each open tool row showed (a file change approval names only its item).
        var toolInputs: [String: JSONValue] = [:]
        /// Elicitation requests (keys) not answered yet: answered `{action}`, not `{decision}` (#1288). Dropped when
        /// answered, when Codex says the request resolved (answered or withdrawn), or when the process ends; kept past
        /// `turn/completed` (Codex resolves a pending request itself).
        var elicitations: Set<String> = []
        /// Text items that streamed deltas and haven't completed.
        var streamed: Set<String> = []
        /// The running turn's last agent message, its result text.
        var lastAgentText: String?
        /// The running turn's last non-retrying `error`.
        var lastError: JSONValue?
        /// The last turn failed because the login isn't valid; reset by the next prompt.
        var authFailure = false
        /// The limit the last rate-limit snapshot showed in force, if any.
        var limit: AgentLimit?
        /// The last five-hour and weekly windows a snapshot reported (a sparse snapshot keeps them).
        var fiveHour: UsageWindow?
        var sevenDay: UsageWindow?
        /// The `configWarning` notices shown on this connection.
        var configWarnings: Set<String> = []
    }

    let lock = Mutex(Fields())
}
