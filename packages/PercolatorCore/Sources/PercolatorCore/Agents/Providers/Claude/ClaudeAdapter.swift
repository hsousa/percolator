import Foundation
import OSLog
import PercolatorProtocol

/// Translates Claude Code's stream-json output (and its transcript JSONL) into `AgentEvent`s, and builds
/// the messages the daemon writes to Claude's stdin. The only code that knows Claude's wire format.
struct ClaudeAdapter {
    enum Mode: Sendable {
        /// `claude --output-format stream-json --include-partial-messages` stdout.
        case stream
        /// `~/.claude/projects/<folder>/<session>.jsonl`: only conversation lines matter; bookkeeping is skipped.
        case transcript
    }

    /// System subtypes that carry nothing a conversation renders (the `task_*` lines and `background_tasks_changed` are
    /// parsed by `taskOutput`).
    static let ignoredSystemSubtypes: Set<String> = [
        "thinking_tokens", "hook_started", "hook_progress", "hook_response", "commands_changed",
        "dev_intent", "ui_invalidate",
        // Git state (rebase, merge, …) is already live via `Session.git`.
        "vcs_state_changed",
        // Claude Code retrying a failed API call; only the final failure (a `result` error) matters, as with Codex's
        // `willRetry` errors.
        "api_retry",
        // A slash command's output, which Claude Code shows locally; it isn't part of the conversation.
        "local_command",
        // Claude Code titling its own session (#854); Percolator names sessions itself (`SessionNamer`), and a second
        // title source would fight it.
        "session_title_changed",
    ]

    /// Top-level types that carry nothing a conversation renders (`rate_limit_event` has its own branch in `decode`).
    static let ignoredTypes: Set<String> = ["keep_alive"]

    /// Longest elapsed time a `tool_progress` line may report (about 31 years); a larger one is clamped to it.
    static let maxElapsedSeconds = 1_000_000_000

    private let mode: Mode
    /// Messages whose final-block counts are kept. Claude sends a message's final blocks before moving far on, so only
    /// the latest few (parallel subagents included) can still receive one.
    static let finalBlockMemory = 64
    /// Final blocks already seen per assistant message; Claude sends them one line at a time.
    private var finalBlockCounts: [String: Int] = [:]
    /// `finalBlockCounts` keys, oldest first.
    private var finalBlockOrder: [String] = []

    /// Messages with a final-block count (for tests).
    var trackedMessageCount: Int { finalBlockCounts.count }
    /// The message currently streaming, per parent tool use ("" for the main thread).
    private var streamingMessage: [String: String] = [:]

    /// The model of the last top-level assistant message (stream mode), which picks the result's `modelUsage` entry.
    private var lastAssistantModel: String?
    /// The turn's main-thread assistant message said `error: "model_not_found"` (#814); reported at the turn's result.
    private var modelNotFoundInTurn = false
    /// A `rate_limit_event` refused this turn (#1079): its error result hit the limit, whatever its text says.
    private var limitRefusedInTurn = false

    /// The turn being decoded is the daemon's idle compaction (#449, `ClaudeConnection.beginTurn`): its compaction notice
    /// says "Compacted while idle".
    var idleCompaction = false

    /// The person runs bare mode on purpose (`ClaudeBareMode.isChosen`): it isn't reported.
    var choseBareMode = false
    /// The process's init line said it runs in bare mode (#1642); reported once.
    private(set) var isBare = false

    /// The time a compacting state begins at (`AgentEvent.compaction`); tests fix it.
    var now: @Sendable () -> Date = { Date() }
    /// A visible compaction is running (its `compacting` status seen, no end yet): the end is sent once.
    private var compacting = false

    /// A turn starts: a compaction an interrupted or exited turn never ended is forgotten.
    mutating func beginTurn(idleCompaction: Bool) {
        self.idleCompaction = idleCompaction
        compacting = false
    }

    /// Input + cache reads + cache writes + output of an assistant message's `usage`; nil when it counts none of them.
    static func usedTokens(_ usage: JSONValue?) -> Int? {
        guard let usage, usage.objectValue != nil else { return nil }
        let counts = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].compactMap { usage[$0]?.intValue }
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    /// What a main-thread assistant message's `usage` says: how full the context is, and the cache TTL it wrote with.
    private static func usageOutputs(_ usage: JSONValue?) -> [ProviderOutput] {
        var outputs: [ProviderOutput] = []
        if let used = usedTokens(usage) { outputs.append(.contextUsage(usedTokens: used)) }
        if let ttl = cacheTTL(usage) { outputs.append(.cacheTTL(seconds: ttl)) }
        return outputs
    }

    /// The prompt cache TTL in seconds an assistant message's request wrote with (`usage.cache_creation`): 3600 when it
    /// wrote any 1 h tokens, else 300 for 5 min ones; nil when it wrote none.
    static func cacheTTL(_ usage: JSONValue?) -> Int? {
        let creation = usage?["cache_creation"]
        if (creation?["ephemeral_1h_input_tokens"]?.intValue ?? 0) > 0 { return 3600 }
        if (creation?["ephemeral_5m_input_tokens"]?.intValue ?? 0) > 0 { return 300 }
        return nil
    }

    init(mode: Mode = .stream) {
        self.mode = mode
    }

    mutating func decode(_ line: Data) -> [ProviderOutput] {
        let json = try? JSONDecoder().decode(JSONValue.self, from: line)
        return decode(line, json: json, sentAt: Self.sentAt(json))
    }

    /// A transcript line's outputs and its `timestamp` (nil when the line has none or it isn't ISO 8601), parsing it once.
    mutating func decodeTranscriptLine(_ line: Data) -> (outputs: [ProviderOutput], timestamp: Date?) {
        let json = try? JSONDecoder().decode(JSONValue.self, from: line)
        let timestamp = Self.sentAt(json)
        return (decode(line, json: json, sentAt: timestamp), timestamp)
    }

    private static func sentAt(_ json: JSONValue?) -> Date? {
        json?["timestamp"]?.stringValue.flatMap(timestamp)
    }

    private static let fractionalTimestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondTimestamp = Date.ISO8601FormatStyle()

    /// A transcript `timestamp` ("2026-10-19T13:38:02.226Z"), with or without fractional seconds.
    static func timestamp(_ text: String) -> Date? {
        (try? fractionalTimestamp.parse(text)) ?? (try? wholeSecondTimestamp.parse(text))
    }

    /// `sentAt` is the line's parsed `timestamp`; it is read only by the `user`, `assistant`, informational and bare slash-command paths,
    /// so other lines never pay for the parse.
    private mutating func decode(_ line: Data, json: JSONValue?, sentAt: @autoclosure () -> Date?) -> [ProviderOutput] {
        guard let json, let type = json["type"]?.stringValue else {
            if mode == .transcript { return [] }
            return [.event(.unrecognized(.string(String(decoding: line.prefix(4096), as: UTF8.self))))]
        }
        if mode == .transcript {
            if type == "system" { return transcriptSystem(json, sentAt: sentAt()) }
            // Transcripts also hold subagent (sidechain), injected (meta) and compaction summary lines that aren't part of the thread.
            guard type == "user" || type == "assistant", json["isSidechain"]?.boolValue != true, json["isMeta"]?.boolValue != true,
                  json["isCompactSummary"]?.boolValue != true else {
                return []
            }
        }
        let parent = json["parent_tool_use_id"]?.stringValue
        switch type {
        case "system":
            let subtype = json["subtype"]?.stringValue ?? ""
            if subtype == "init" { return [.event(.sessionStarted(sessionInfo(json)))] + bareStart(json) }
            if let output = Self.taskOutput(subtype: subtype, json) { return [output] }
            if subtype == "informational", let notice = Self.informationalNotice(json, sentAt: sentAt()) { return [.event(.notice(notice))] }
            if subtype == "compact_boundary" { return compactionEnd(parent: parent) + compactBoundary(json, parent: parent, sentAt: sentAt()) }
            if subtype == "code_change_published", let notice = Self.codeChangeNotice(json, sentAt: sentAt()) { return [.event(.notice(notice))] }
            if subtype == "status" { return compactionStatus(json) }
            if subtype == "permission_check_status" { return Self.permissionCheck(json).map { [.event(.toolActivity($0))] } ?? [] }
            if subtype == "quick_reply" { return Self.quickReply(json).map { [.quickReply($0)] } ?? [] }
            if subtype == "permission_denied" { return [.event(.notice(Self.permissionDenial(json)))] }
            return Self.ignoredSystemSubtypes.contains(subtype) ? [] : [.event(.unrecognized(Self.capped(json)))]
        case "stream_event":
            return streamEvent(json["event"] ?? .null, parent: parent).map { .event($0) }
        case "assistant":
            var outputs: [ProviderOutput] = assistant(json["message"] ?? .null, parent: parent, sentAt: sentAt()).map { .event($0) }
            // Only the main thread's last message says how full the context is; a subagent has a context of its own.
            if mode == .stream, parent == nil {
                if json["error"]?.stringValue == Self.modelNotFoundError { modelNotFoundInTurn = true }
                if let model = json["message"]?["model"]?.stringValue, model != "<synthetic>" { lastAssistantModel = model }
                outputs += Self.usageOutputs(json["message"]?["usage"])
            }
            return outputs
        case "user":
            return (mode == .stream ? Self.backgroundOutput(json) : []) + user(json, parent: parent, sentAt: sentAt()).map { .event($0) }
        case "result":
            return resultOutputs(json)
        case "control_response":
            return controlResponse(json["response"] ?? .null).map { [$0] } ?? []
        case "control_request":
            // Without an id there is nothing to answer, so surface it as unrecognized instead of a request nobody can resolve.
            guard json["request_id"]?.stringValue != nil else { return [.event(.unrecognized(Self.capped(json)))] }
            return [controlRequest(json)]
        case "control_cancel_request":
            guard let id = json["request_id"]?.stringValue else { return [] }
            return [.controlCancelled(requestID: id)]
        default:
            if type == "rate_limit_event" { return rateLimitOutputs(json) }
            if type == "command_lifecycle" { return mode == .stream ? Self.lifecycle(json) : [] }
            if type == "tool_progress" { return Self.toolProgress(json).map { [.event(.toolActivity($0))] } ?? [] }
            return Self.ignoredTypes.contains(type) ? [] : [.event(.unrecognized(Self.capped(json)))]
        }
    }

    /// What the `initialize` answer's `capabilities` name when Claude answers a message sent mid-turn (#1512). Internal to
    /// Claude Code: without it messages queue in the daemon.
    static let quickReplyCapability = "quick_reply_v1"

    /// A `quick_reply` line (#1512): the answer to a message sent with `quick_reply`; nil without its id or text.
    private static func quickReply(_ json: JSONValue) -> QuickReply? {
        guard let id = json["message_uuid"]?.stringValue, let text = json["text"]?.stringValue,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return QuickReply(messageID: id, text: QuickReply.capped(text))
    }

    /// A message changing state in Claude's own queue: only `started` (a turn read it) says anything. The runner
    /// ignores an id it didn't deliver (a prompt that started a turn, a `/loop` wakeup).
    private static func lifecycle(_ json: JSONValue) -> [ProviderOutput] {
        guard json["state"]?.stringValue == "started", let id = json["command_uuid"]?.stringValue else { return [] }
        return [.deliveryRead(promptID: id)]
    }

    /// A `result` line: the turn's end, after what it says about the turn (context window, woken, answered prompts,
    /// a refused model, a usage limit). `hitLimit` (#1079) when the result is a limit or a `rate_limit_event` refused
    /// this turn.
    private mutating func resultOutputs(_ json: JSONValue) -> [ProviderOutput] {
        var result = TurnResult(
            isError: json["is_error"]?.boolValue ?? false,
            subtype: json["subtype"]?.stringValue ?? "unknown",
            text: json["result"]?.stringValue,
            durationMs: json["duration_ms"]?.intValue,
            costUSD: json["total_cost_usd"]?.doubleValue
        )
        if result.isError, result.subtype == "success" { Self.logFlaggedSuccess(json) }
        let window = contextWindow(json["modelUsage"]).map { [ProviderOutput.contextWindow($0.window, model: $0.model)] } ?? []
        // A turn a background task's notification woke the idle agent for (#484), said right before its end.
        var woken: [ProviderOutput] = json["origin"]?["kind"]?.stringValue == Self.taskNotificationOrigin ? [.taskNotificationTurn] : []
        // The prompts this turn answered (#992): one Claude folded into a notification's turn is listed here.
        let answered = json["user_message_uuids"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if !answered.isEmpty { woken.append(.answeredPrompts(answered)) }
        // A turn refused for its model (#814): said right before its end, so the problem is recorded with it.
        let modelRefused = takeModelNotFound(json, isError: result.isError)
        if modelRefused { woken.append(.modelUnavailable) }
        let refused = limitRefusedInTurn
        limitRefusedInTurn = false
        // A turn refused by a usage limit: the limit first, so it is recorded before the turn ends.
        if result.isError, let limit = LimitDetector.limit(fromResultText: result.text, apiErrorStatus: json["api_error_status"]?.intValue) {
            result.hitLimit = true
            return window + [.event(.limitReached(limit))] + woken + [.event(.turnCompleted(result))]
        }
        if result.isError, refused { result.hitLimit = true }
        // #1465: a turn that ended normally despite the flag, once nothing above (limit, refused model) claimed it.
        if result.hitLimit != true, !modelRefused, Self.isCompletedButFlagged(json) { result.isError = false }
        return window + woken + [.event(.turnCompleted(result))]
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "claude-result")

    /// A turn Claude ended normally (`terminal_reason` "completed", `stop_reason` "end_turn", no API error) but flagged
    /// `is_error` (#1465): once its process holds an entry in `errors`, every later result carries the flag, the agent's
    /// own reply as `result`. A real failure ends otherwise (`api_error`, `aborted_streaming`, `stop_sequence`) or says
    /// neither field.
    private static func isCompletedButFlagged(_ json: JSONValue) -> Bool {
        json["is_error"]?.boolValue == true && json["subtype"]?.stringValue == "success"
            && json["terminal_reason"]?.stringValue == "completed" && json["stop_reason"]?.stringValue == "end_turn"
            && json["api_error_status"]?.intValue == nil
    }

    /// Longest `errors` entry the private log line keeps.
    private static let loggedErrorLength = 300

    /// The public face of Claude's `errors` entries: each one's leading `[tag]` (`[ede_diagnostic]`, at most 40
    /// characters), else "untagged". The rest can quote tool output or paths, so it is never logged public.
    static func errorKinds(_ errors: [JSONValue]) -> [String] {
        errors.map { entry in
            guard let text = entry.stringValue, text.hasPrefix("["), let close = text.firstIndex(of: "]"),
                  text.distance(from: text.startIndex, to: close) < 40 else { return "untagged" }
            return String(text[...close])
        }
    }

    /// Claude can end a turn `is_error` with `subtype` "success" and the agent's own reply as `result` (#1465). Logs the
    /// line's shape, never the reply, so an occurrence shows what Claude sent: every key with its scalar value, `result`
    /// as its length, objects and arrays as their size, `errors` as their kinds; the entries themselves go private.
    private static func logFlaggedSuccess(_ json: JSONValue) {
        guard let object = json.objectValue else { return }
        let fields = object.keys.sorted().map { key -> String in
            let value = object[key] ?? .null
            if key == "result" { return "result=\(value.stringValue?.count ?? 0) chars" }
            if key == "errors", let errors = value.arrayValue { return "errors=\(errorKinds(errors))" }
            if let string = value.stringValue { return "\(key)=\(string.prefix(60))" }
            if let bool = value.boolValue { return "\(key)=\(bool)" }
            if let int = value.intValue { return "\(key)=\(int)" }
            if let double = value.doubleValue { return "\(key)=\(double)" }
            if let array = value.arrayValue { return "\(key)=[\(array.count)]" }
            if let nested = value.objectValue { return "\(key)={\(nested.keys.sorted().joined(separator: ","))}" }
            return "\(key)=null"
        }
        logger.log("result flagged is_error with subtype success: \(fields.joined(separator: " "), privacy: .public)")
        if let errors = object["errors"]?.arrayValue, !errors.isEmpty {
            let entries = errors.map { String(($0.stringValue ?? "?").prefix(loggedErrorLength)) }
            logger.log("flagged result errors: \(entries.joined(separator: " | "), privacy: .private)")
        }
    }

    /// Claude reports its rate limit windows as it goes; only one that refuses (not "allowed") means anything.
    private mutating func rateLimitOutputs(_ json: JSONValue) -> [ProviderOutput] {
        let info = json["rate_limit_info"] ?? .null
        var outputs: [ProviderOutput] = []
        let windows = info["unifiedWindows"]
        let fiveHour = Self.usageWindow(windows?["five_hour"], minutes: Self.fiveHourMinutes)
        let sevenDay = Self.usageWindow(windows?["seven_day"], minutes: Self.sevenDayMinutes)
        if fiveHour != nil || sevenDay != nil { outputs.append(.usageWindows(fiveHour: fiveHour, sevenDay: sevenDay)) }
        if let limit = LimitDetector.limit(fromInfo: info) {
            limitRefusedInTurn = true
            outputs.append(.event(.limitReached(limit)))
        }
        return outputs
    }

    /// Claude's error for a model the API doesn't know or the account can't use, on the synthetic assistant message.
    static let modelNotFoundError = "model_not_found"

    /// Whether an error `result` ends a turn refused for its model (#814): the turn's assistant said `model_not_found`, or
    /// the result says HTTP 404 `not_found_error`. Never text matching. Resets the turn's flag either way.
    private mutating func takeModelNotFound(_ json: JSONValue, isError: Bool) -> Bool {
        defer { modelNotFoundInTurn = false }
        guard isError else { return false }
        let notFound = json["api_error_status"]?.intValue == 404 && json["api_error_type"]?.stringValue == "not_found_error"
        return modelNotFoundInTurn || notFound
    }

    /// The context window in a result's `modelUsage`: the entry of the main thread's last assistant model, else the largest.
    /// `model` is the key it matched (nil when it fell back to the largest without a match).
    private func contextWindow(_ modelUsage: JSONValue?) -> (window: Int, model: String?)? {
        guard let entries = modelUsage?.objectValue else { return nil }
        let windows = entries.compactMapValues { $0["contextWindow"]?.intValue.flatMap { $0 > 0 ? $0 : nil } }
        if let lastAssistantModel, let window = windows[lastAssistantModel] { return (window, lastAssistantModel) }
        return windows.values.max().map { ($0, nil) }
    }

    /// A `control_response` line's `response`; nil without a request id or a known subtype.
    private func controlResponse(_ response: JSONValue) -> ProviderOutput? {
        guard let id = response["request_id"]?.stringValue else { return nil }
        switch response["subtype"]?.stringValue {
        case "success": return .controlResponse(requestID: id, result: .success(response["response"] ?? .null))
        case "error": return .controlResponse(requestID: id, result: .failure(ProviderFailure(message: response["error"]?.stringValue ?? "")))
        default: return nil
        }
    }

    /// The error a process's first bare init line adds (Claude prints one per turn).
    private mutating func bareStart(_ json: JSONValue) -> [ProviderOutput] {
        guard !isBare, ClaudeBareMode.isBare(initLine: json) else { return [] }
        isBare = true
        return choseBareMode ? [] : [.event(.notice(AgentNotice(level: .error, text: ClaudeBareMode.notice, sentAt: now())))]
    }

    private func sessionInfo(_ json: JSONValue) -> AgentSessionInfo {
        AgentSessionInfo(
            conversationID: json["session_id"]?.stringValue ?? "",
            model: json["model"]?.stringValue,
            cwd: json["cwd"]?.stringValue,
            permissionMode: json["permissionMode"]?.stringValue,
            slashCommands: json["slash_commands"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            agentVersion: json["claude_code_version"]?.stringValue
        )
    }

    private mutating func streamEvent(_ event: JSONValue, parent: String?) -> [AgentEvent] {
        let thread = parent ?? ""
        switch event["type"]?.stringValue {
        case "message_start":
            guard let id = event["message"]?["id"]?.stringValue else { return [] }
            streamingMessage[thread] = id
            return [.messageStarted(MessageStart(messageID: id, parentToolUseID: parent))]
        case "content_block_start":
            guard let id = streamingMessage[thread], let index = event["index"]?.intValue,
                  let block = event["content_block"] else { return [] }
            return [.blockStarted(BlockStart(messageID: id, index: index, block: Self.contentBlock(block)))]
        case "content_block_delta":
            guard let id = streamingMessage[thread], let index = event["index"]?.intValue, let delta = event["delta"] else { return [] }
            switch delta["type"]?.stringValue {
            case "text_delta":
                return [.blockDelta(BlockDelta(messageID: id, index: index, kind: .text, text: delta["text"]?.stringValue ?? ""))]
            case "thinking_delta":
                return [.blockDelta(BlockDelta(messageID: id, index: index, kind: .thinking, text: delta["thinking"]?.stringValue ?? ""))]
            default:
                // Tool input and signature deltas: the final block carries the complete value.
                return []
            }
        default:
            // content_block_stop, message_delta, message_stop and future streaming internals.
            return []
        }
    }

    private mutating func assistant(_ message: JSONValue, parent: String?, sentAt: Date?) -> [AgentEvent] {
        guard let id = message["id"]?.stringValue, let content = message["content"]?.arrayValue else { return [] }
        let start = finalBlockCounts[id, default: 0]
        if finalBlockCounts[id] == nil {
            finalBlockOrder.append(id)
            if finalBlockOrder.count > Self.finalBlockMemory {
                finalBlockCounts[finalBlockOrder.removeFirst()] = nil
            }
        }
        finalBlockCounts[id] = start + content.count
        return [.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: parent, startIndex: start, blocks: content.map(Self.contentBlock), sentAt: sentAt))]
    }

    private func user(_ json: JSONValue, parent: String?, sentAt: Date?) -> [AgentEvent] {
        let id = json["uuid"]?.stringValue ?? UUID().uuidString.lowercased()
        let taskNotification = json["origin"]?["kind"]?.stringValue == Self.taskNotificationOrigin
        // Live, Claude Code marks what it sends itself (a compact summary, a skill's instructions) `isSynthetic` (or `isMeta`):
        // its text is never a prompt; a tool result it carries still counts. Transcript mode drops `isMeta` lines earlier.
        let injectedLine = mode == .stream && (json["isSynthetic"]?.boolValue == true || json["isMeta"]?.boolValue == true)
        var noticeCount = 0
        // Claude Code's own injection in a rebuilt transcript: a notice (the first takes the line's id), never a prompt.
        func injected(_ text: String) -> AgentEvent? {
            guard mode == .transcript, !Self.isLocalCommandOutput(text),
                  let notice = Self.injectedNotice(text, taskNotification: taskNotification) else { return nil }
            defer { noticeCount += 1 }
            return .notice(AgentNotice(id: noticeCount == 0 ? id : "\(id)-\(noticeCount)", level: .info, text: notice, sentAt: sentAt))
        }
        switch json["message"]?["content"] {
        case .string(let text):
            if injectedLine { return [] }
            if let notice = injected(text) { return [notice] }
            guard let text = userText(text) else { return [] }
            return [.userMessage(UserMessage(id: id, text: text, parentToolUseID: parent, sentAt: sentAt))]
        case .array(let blocks):
            var events: [AgentEvent] = []
            var texts: [String] = []
            var images: [PromptAttachment] = []
            var previousText = ""
            // The line's `tool_use_result` (transcript: `toolUseResult`) describes its one tool result; with several it
            // can't be told which, so none gets the answers.
            let toolResultCount = blocks.count { $0["type"]?.stringValue == "tool_result" }
            let answers = toolResultCount == 1 ? Self.questionAnswers(json[mode == .stream ? "tool_use_result" : "toolUseResult"]) : nil
            for block in blocks {
                switch block["type"]?.stringValue {
                case "text":
                    if injectedLine {
                        continue
                    } else if let notice = injected(block["text"]?.stringValue ?? "") {
                        events.append(notice)
                    } else if let text = userText(block["text"]?.stringValue ?? "") {
                        texts.append(text)
                    }
                    previousText = block["text"]?.stringValue ?? ""
                case "image":
                    // Rebuilt transcripts only: the hash finds the agent's stored attachment and the token the text before it
                    // ends with gives its number (`AttachmentResolution`); live stream records never carry the person's prompt.
                    guard mode == .transcript, block["source"]?["type"]?.stringValue == "base64",
                          let base64 = block["source"]?["data"]?.stringValue, let bytes = Data(base64Encoded: base64) else { continue }
                    images.append(AttachmentResolution.placeholder(AttachmentID(hashing: bytes), number: AttachmentResolution.trailingTokenNumber(previousText)))
                    previousText = ""
                case "tool_result":
                    guard let toolUseID = block["tool_use_id"]?.stringValue else { continue }
                    let resultContent = block["content"] ?? .null
                    let resolved = Self.resultContent(of: resultContent)
                    events.append(.toolResult(ProviderText.toolResult(
                        toolUseID: toolUseID, content: resolved.text, isError: block["is_error"]?.boolValue ?? false,
                        images: resolved.images, questionAnswers: answers
                    )))
                default:
                    continue
                }
            }
            if !texts.isEmpty || !images.isEmpty {
                // With images, the text blocks are fragments of one prompt around them: joined as typed.
                let text = texts.joined(separator: images.isEmpty ? "\n" : "")
                events.insert(.userMessage(UserMessage(
                    id: id, text: text, parentToolUseID: parent, sentAt: sentAt, attachments: images.isEmpty ? nil : images
                )), at: 0)
            }
            return events
        default:
            return []
        }
    }

    /// What a user text shows, or nil when it is Claude Code's local-command bookkeeping. Claude Code records a slash
    /// command as `<command-name>`/`<command-message>`/`<command-args>` and its output as `<local-command-stdout>`
    /// (or `-stderr`, `-caveat`) user text. A command shows as the line the person typed (`/model args`) when a
    /// transcript is rebuilt; live, the daemon already echoed what was typed. Its output only ever showed in Claude's
    /// own terminal UI, so it is dropped.
    private func userText(_ text: String) -> String? {
        if Self.isLocalCommandOutput(text) { return nil }
        guard let command = Self.slashCommand(text) else { return text }
        return mode == .transcript ? command : nil
    }

    static let localCommandTags = ["local-command-stdout", "local-command-stderr", "local-command-caveat"]

    /// Whether `text` is nothing but one `<local-command-…>` element.
    static func isLocalCommandOutput(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return localCommandTags.contains { trimmed.hasPrefix("<\($0)>") && trimmed.hasSuffix("</\($0)>") }
    }

    /// A transcript user line's `origin.kind` when Claude Code wrote it to deliver a background task's notification.
    static let taskNotificationOrigin = "task-notification"

    /// Tags Claude Code wraps context it injects as user text in; a text that is one whole such element isn't a prompt.
    static let injectedTags = ["task-notification", "system-reminder"]

    /// The notice text a transcript user text shows instead of a prompt row, or nil when it is a prompt: any text of a
    /// `task-notification`-origin line, or a text that is nothing but one `injectedTags` element. A prompt merely
    /// mentioning a tag stays a prompt. Shared with `ClaudeTranscriptFork.isRealPrompt`.
    static func injectedNotice(_ text: String, taskNotification: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = injectedTags.first { tag in
            // Exactly one element: its first closing tag is the text's end.
            trimmed.hasPrefix("<\(tag)>") && trimmed.range(of: "</\(tag)>").map { $0.upperBound == trimmed.endIndex } == true
        }
        guard taskNotification || tag == "task-notification" else {
            guard let tag else { return nil }
            // The daemon's own continuation after a restart (#494) reads as it did live.
            let inner = trimmed.dropFirst(tag.count + 2).dropLast(tag.count + 3)
            if ChildEvent.isChildEvent(String(inner)) { return ChildEvent.noticeText(fromBody: String(inner)) }
            if SessionMessage.isSessionMessage(String(inner)) { return SessionMessage.noticeText(fromBody: String(inner)) }
            if MergeQueueText.isReturned(String(inner)) { return MergeQueueText.noticeText(fromBody: String(inner)) }
            return TurnContinuation.isContinuation(String(inner)) ? TurnContinuation.noticeText : "Injected context"
        }
        let status = element("status", in: trimmed)
        let summary = element("summary", in: trimmed)
        let text = switch (status, summary) {
        case let (status?, summary?): "Background task \(status): \(summary)"
        case let (status?, nil): "Background task \(status)"
        case let (nil, summary?): "Background task: \(summary)"
        case (nil, nil): "Background task notification"
        }
        return ProviderText.capped(text)
    }

    /// The trimmed text of the first `<name>…</name>` in `text`; nil when absent or blank.
    private static func element(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else {
            return nil
        }
        let value = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// `text` trimmed when it is a bare one-line `/name args` (no `<local-command-…>` wrapper), else nil.
    static func bareSlashCommand(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), trimmed.count > 1, trimmed.count <= 1000, !trimmed.contains(where: \.isNewline) else { return nil }
        return trimmed
    }

    /// `/name args` when `text` is nothing but Claude Code's `<command-…>` elements naming a command, else nil.
    static func slashCommand(_ text: String) -> String? {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard rest.hasPrefix("<command-") else { return nil }
        var fields: [String: String] = [:]
        while !rest.isEmpty {
            guard let tag = ["command-name", "command-message", "command-args"].first(where: { rest.hasPrefix("<\($0)>") }),
                  let close = rest.range(of: "</\(tag)>") else { return nil }
            fields[tag] = String(rest[rest.index(rest.startIndex, offsetBy: tag.count + 2)..<close.lowerBound])
            rest = rest[close.upperBound...].drop(while: \.isWhitespace)
        }
        guard let name = fields["command-name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let command = name.hasPrefix("/") ? name : "/" + name
        let args = fields["command-args"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return args.isEmpty ? command : "\(command) \(args)"
    }

    private func controlRequest(_ json: JSONValue) -> ProviderOutput {
        let id = json["request_id"]?.stringValue ?? ""
        let request = json["request"] ?? .null
        let subtype = request["subtype"]?.stringValue ?? ""
        guard subtype == "can_use_tool", let toolName = request["tool_name"]?.stringValue else {
            return .unsupportedControlRequest(id: id, subtype: subtype)
        }
        let input = request["input"] ?? .object([:])
        let wireInput = Self.capped(input)
        return .permission(PermissionRequest(
            id: id,
            toolName: toolName,
            toolUseID: request["tool_use_id"]?.stringValue,
            input: wireInput,
            description: request["description"]?.stringValue.map { Self.truncated($0).0 },
            questions: toolName == "AskUserQuestion" ? Self.questions(wireInput) : nil
        ), fullInput: input)
    }

    static func contentBlock(_ block: JSONValue) -> ContentBlock {
        switch block["type"]?.stringValue {
        case "text":
            .text(block["text"]?.stringValue ?? "")
        case "thinking":
            .thinking(block["thinking"]?.stringValue ?? "")
        case "tool_use":
            .toolUse(ToolUse(id: block["id"]?.stringValue ?? "", name: block["name"]?.stringValue ?? "", input: capped(block["input"] ?? .object([:]))))
        case let type:
            .other(type ?? "unknown")
        }
    }

    static func questions(_ input: JSONValue) -> [UserQuestion] {
        (input["questions"]?.arrayValue ?? []).compactMap { question in
            guard let text = question["question"]?.stringValue else { return nil }
            return UserQuestion(
                question: text,
                header: question["header"]?.stringValue,
                options: (question["options"]?.arrayValue ?? []).compactMap { option in
                    option["label"]?.stringValue.map {
                        QuestionOption(label: $0, description: option["description"]?.stringValue, preview: option["preview"]?.stringValue)
                    }
                },
                multiSelect: question["multiSelect"]?.boolValue ?? false
            )
        }
    }

    /// An `AskUserQuestion` result's `{questions, answers, annotations: {question: {notes?, preview?}}}` as the person's
    /// answers: in `questions` order (answer keys sorted when absent), unanswered questions skipped, strings capped. Nil
    /// for any other result or one with no string answer.
    static func questionAnswers(_ result: JSONValue?) -> [QuestionAnswer]? {
        guard let answers = result?["answers"]?.objectValue else { return nil }
        let asked = (result?["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
        let order = asked.isEmpty ? answers.keys.sorted() : asked
        let annotations = result?["annotations"]?.objectValue ?? [:]
        let kept: [QuestionAnswer] = order.compactMap { question in
            guard let answer = answers[question]?.stringValue else { return nil }
            let note = annotations[question]
            return QuestionAnswer(
                question: truncated(question).0, answer: truncated(answer).0,
                notes: note?["notes"]?.stringValue.map { truncated($0).0 }, preview: note?["preview"]?.stringValue.map { truncated($0).0 }
            )
        }
        return kept.isEmpty ? nil : Array(kept.prefix(QuestionAnswer.maxCount))
    }

    /// The `task_* lines and the live-task list; nil for any other subtype.
    private static func taskOutput(subtype: String, _ json: JSONValue) -> ProviderOutput? {
        let kind: TaskSignal.Kind
        switch subtype {
        case "task_started": kind = .started
        case "task_progress": kind = .progress
        case "task_updated": kind = .updated
        case "task_notification": kind = .notification
        case "background_tasks_changed":
            return .liveTasks((json["tasks"]?.arrayValue ?? []).compactMap { entry in
                entry["task_id"]?.stringValue.map { LiveTask(taskID: $0, runID: entry["run_id"]?.stringValue) }
            })
        default: return nil
        }
        guard let taskID = json["task_id"]?.stringValue, !taskID.isEmpty else { return .event(.unrecognized(capped(json))) }
        let usage = json["usage"]
        return .task(TaskSignal(
            kind: kind, taskID: taskID, runID: json["run_id"]?.stringValue, toolUseID: json["tool_use_id"]?.stringValue,
            title: json["description"]?.stringValue, taskType: json["task_type"]?.stringValue,
            // A foreground Bash call past its timeout moves to the background: `task_updated` patch `is_backgrounded:true` (#616).
            isBackgrounded: json["patch"]?["is_backgrounded"]?.boolValue ?? json["is_backgrounded"]?.boolValue, subagentType: json["subagent_type"]?.stringValue,
            prompt: json["prompt"]?.stringValue,
            status: json["patch"]?["status"]?.stringValue ?? json["status"]?.stringValue,
            endedAt: json["patch"]?["end_time"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) },
            tokens: usage?["total_tokens"]?.intValue, toolUses: usage?["tool_uses"]?.intValue, durationMs: usage?["duration_ms"]?.intValue,
            lastTool: json["last_tool_name"]?.stringValue, summary: json["summary"]?.stringValue,
            outputFile: json["output_file"]?.stringValue
        ))
    }

    /// A Bash call started in the background answers with where its output goes ("Output is being written to: <path>. You will
    /// be notified…") and names its task in `tool_use_result.backgroundTaskId`; the command's `task_started` has no path.
    /// So does a foreground one Claude Code moved to the background on its timeout (#616): its `task_started` said
    /// `is_backgrounded: false` and nothing else says otherwise, so the signal marks the task background.
    private static func backgroundOutput(_ json: JSONValue) -> [ProviderOutput] {
        guard let taskID = json["tool_use_result"]?["backgroundTaskId"]?.stringValue, !taskID.isEmpty else { return [] }
        var signal = TaskSignal(kind: .output, taskID: taskID, isBackgrounded: true)
        for block in json["message"]?["content"]?.arrayValue ?? [] where block["type"]?.stringValue == "tool_result" {
            let text = Self.text(of: block["content"] ?? .null)
            if let match = text.firstMatch(of: /Output is being written to: (\S+?)\.(?:\s|$)/) {
                signal.toolUseID = block["tool_use_id"]?.stringValue
                signal.outputFile = String(match.1)
                break
            }
        }
        return [.task(signal)]
    }

    /// A transcript `system` line: notices, compactions and unavailable slash commands; the rest is bookkeeping.
    private mutating func transcriptSystem(_ json: JSONValue, sentAt: @autoclosure () -> Date?) -> [ProviderOutput] {
        guard json["isSidechain"]?.boolValue != true else { return [] }
        switch json["subtype"]?.stringValue {
        case "informational":
            return Self.informationalNotice(json, sentAt: sentAt()).map { [.event(.notice($0))] } ?? []
        case "local_command":
            // An unavailable slash command has no `<command-name>` user line, only this bare `/name args` system
            // line (live, the daemon echoes what was typed).
            guard let command = json["content"]?.stringValue.flatMap(Self.bareSlashCommand) else { return [] }
            let id = json["uuid"]?.stringValue ?? UUID().uuidString.lowercased()
            return [.event(.userMessage(UserMessage(id: id, text: command, parentToolUseID: nil, sentAt: sentAt())))]
        case "compact_boundary":
            return compactBoundary(json, parent: nil, sentAt: sentAt())
        default:
            return []
        }
    }

    /// A main-thread `system`/`compact_boundary` line (#232) as an info notice, "Conversation compacted" or "Conversation
    /// auto-compacted" (`trigger` "auto"), with "· 27k → 8.1k tokens" when its metadata has both counts, neither negative (stream
    /// `compact_metadata.pre_tokens`/`post_tokens`, transcript `compactMetadata.preTokens`/`postTokens`); the count left
    /// becomes the context usage. A subagent's compaction (`parent`) is its own context: nothing. Claude Code's own idle
    /// compaction never reaches a non-interactive agent (interactive sessions only); the daemon's (#449, `idleCompaction`)
    /// says "Compacted while idle".
    private mutating func compactBoundary(_ json: JSONValue, parent: String?, sentAt: Date?) -> [ProviderOutput] {
        guard parent == nil else { return [] }
        let metadata = json["compact_metadata"] ?? json["compactMetadata"]
        let before = metadata?["pre_tokens"]?.intValue ?? metadata?["preTokens"]?.intValue
        let after = metadata?["post_tokens"]?.intValue ?? metadata?["postTokens"]?.intValue
        var text = if mode == .stream, idleCompaction {
            Self.idleCompactionLabel
        } else {
            metadata?["trigger"]?.stringValue == "auto" ? "Conversation auto-compacted" : "Conversation compacted"
        }
        var outputs: [ProviderOutput] = []
        if let before, let after, before >= 0, after >= 0 {
            text += " · \(TokenCountText.compact(before)) → \(TokenCountText.compact(after)) tokens"
            if mode == .stream { outputs.append(.contextUsage(usedTokens: after)) }
        }
        return [.event(.notice(AgentNotice(id: json["uuid"]?.stringValue, level: .info, text: text, sentAt: sentAt)))] + outputs
    }

    /// `system`/`status` (#910): `compacting` starts the live compaction state, the status that carries `compact_result`
    /// (success or not) ends it; other statuses (`requesting`, a bare null) carry nothing a conversation shows. Stream
    /// only, and never for the daemon's idle compaction (a housekeeping turn with no rows). Claude gives no progress.
    private mutating func compactionStatus(_ json: JSONValue) -> [ProviderOutput] {
        guard mode == .stream, !idleCompaction else { return [] }
        if json["status"]?.stringValue == "compacting" {
            guard !compacting else { return [] }
            compacting = true
            return [.event(.compaction(CompactionActivity(active: true, startedAt: now())))]
        }
        return json["compact_result"] == nil ? [] : compactionEnd(parent: nil)
    }

    /// The end of a running compaction state, once.
    private mutating func compactionEnd(parent: String?) -> [ProviderOutput] {
        guard parent == nil, compacting else { return [] }
        compacting = false
        return [.event(.compaction(CompactionActivity(active: false)))]
    }

    static let idleCompactionLabel = "Compacted while idle"

    /// A `system`/`informational` line (e.g. "Unknown command: /celar. Did you mean /clear?") as a notice: `level` `warning`
    /// → warning, `error` → error, `notice`/absent/other → info; `text` capped like a payload string. Nil when `content`
    /// isn't non-blank text (nothing to show).
    private static func informationalNotice(_ json: JSONValue, sentAt: Date?) -> AgentNotice? {
        guard let content = json["content"]?.stringValue, !content.allSatisfy(\.isWhitespace) else { return nil }
        return AgentNotice(
            id: json["uuid"]?.stringValue, level: AgentNoticeLevel(provider: json["level"]?.stringValue),
            text: ProviderText.capped(content), sentAt: sentAt
        )
    }

    /// A `system`/`code_change_published` line (#1298): Claude Code pushed a branch or changed a pull request itself.
    /// An info notice naming the change (`action` past tense, `identifier` the PR number) over its `url`.
    private static func codeChangeNotice(_ json: JSONValue, sentAt: Date?) -> AgentNotice? {
        func field(_ key: String) -> String? {
            json[key]?.stringValue.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        }
        let url = field("url")
        let isPullRequest = url.map { $0.contains("/pull/") || $0.contains("/merge_requests/") } ?? false
        var text = isPullRequest ? "Pull request" : "Code change"
        if let identifier = field("identifier") { text += " #" + ProviderText.capped(identifier) }
        if let action = field("action") { text += " " + ProviderText.capped(action) }
        if let url { text += "\n" + ProviderText.capped(url) }
        guard text != "Code change" else { return nil }
        return AgentNotice(id: json["uuid"]?.stringValue, level: .info, text: text, sentAt: sentAt)
    }

    /// A `system`/`permission_denied` line (#812, auto mode): a warning on the denied call's row (`tool_use_id`), every
    /// field optional. Heading by `decision_reason_type`: `classifier` with no verdict (`decision_reason` exactly
    /// "Classifier unavailable", or a message saying "gave no verdict") → couldn't evaluate, other `classifier` → blocked,
    /// anything else → denied, named by `tool_name` when present; then `message` (else `decision_reason`), capped.
    static func permissionDenial(_ json: JSONValue) -> AgentNotice {
        func nonBlank(_ key: String) -> String? {
            json[key]?.stringValue.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        }
        let message = nonBlank("message")
        let reason = nonBlank("decision_reason")
        let toolUseID = nonBlank("tool_use_id")
        let outcome: String
        if json["decision_reason_type"]?.stringValue == "classifier" {
            let noVerdict = reason?.caseInsensitiveCompare("Classifier unavailable") == .orderedSame
                || message?.localizedCaseInsensitiveContains("gave no verdict") == true
            outcome = noVerdict ? "auto mode couldn't evaluate it" : "auto mode blocked it"
        } else {
            outcome = "permission denied"
        }
        // Named even with a call id: a call the client can't find leaves the notice as its own row.
        var text = nonBlank("tool_name").map { "\($0) not run: \(outcome)" } ?? "Not run: \(outcome)"
        if let detail = message ?? reason { text += "\n" + ProviderText.capped(detail) }
        return AgentNotice(id: json["uuid"]?.stringValue, level: .warning, text: text, toolUseID: toolUseID)
    }

    /// Tool result content is a string or a list of blocks; only text is kept (a picture adds nothing: see `resultContent`).
    static func text(of content: JSONValue) -> String {
        resultContent(of: content, decodingImages: false).text
    }

    /// A tool result's text and picture thumbnails (#318, #855). A picture shown as a thumbnail leaves no text; one that
    /// can't be (skipped, past the cap) says `[image not shown]`. Claude Code's model-facing image note (a whole text
    /// block `[Image: source: …]`, with a local path) is dropped.
    static func resultContent(of content: JSONValue, decodingImages: Bool = true) -> (text: String, images: [ToolResultImage]?) {
        switch content {
        case .string(let text):
            return (text, nil)
        case .array(let blocks):
            var parts: [String] = []
            var images: [ToolResultImage] = []
            for block in blocks {
                switch block["type"]?.stringValue {
                case "text":
                    let text = block["text"]?.stringValue ?? ""
                    if !isImageNote(text) { parts.append(text) }
                case "image":
                    guard decodingImages else { continue }
                    if images.count < ToolResultImage.maxCount, let thumbnail = ToolResultImages.thumbnail(ofBlock: block) {
                        images.append(thumbnail)
                    } else {
                        parts.append("[image not shown]")
                    }
                case let type: parts.append("[\(type ?? "content")]")
                }
            }
            return (parts.joined(separator: "\n"), images.isEmpty ? nil : images)
        default:
            return ("", nil)
        }
    }

    /// `[Image: source: <path>, original WxH, displayed at WxH. …]` as one whole single-line text block.
    private static func isImageNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("[Image: source: ") && trimmed.hasSuffix("]") && !trimmed.contains("\n")
    }

    /// Longest string kept inside a tool input or an unrecognized payload; longer ones are cut and say so.
    static let maxPayloadStringLength = ToolResult.maxContentLength
    /// Largest encoded size of a tool input or unrecognized payload; a bigger one is replaced by a preview.
    /// Keeps one event far below the 16 MiB frame limit, which would otherwise drop the client's connection.
    static let maxPayloadBytes = 256 * 1024

    /// `value` with long strings truncated (the result stays valid JSON) and, if it is still too big,
    /// replaced by `{"truncated": true, "preview": "<start of its JSON>"}`.
    static func capped(_ value: JSONValue) -> JSONValue {
        let shortened = shortenStrings(value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(shortened), data.count > maxPayloadBytes else { return shortened }
        return .object(["truncated": .bool(true), "preview": .string(String(decoding: data.prefix(4096), as: UTF8.self))])
    }

    private static func shortenStrings(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text):
            return .string(ProviderText.capped(text))
        case .array(let items):
            return .array(items.map(shortenStrings))
        case .object(let object):
            return .object(object.mapValues(shortenStrings))
        default:
            return value
        }
    }

    static func truncated(_ text: String) -> (String, Bool) {
        guard text.count > ToolResult.maxContentLength else { return (text, false) }
        return (String(text.prefix(ToolResult.maxContentLength)), true)
    }

    // MARK: Messages to Claude (each one NDJSON line, newline included)

    static func userMessage(_ turn: TurnRequest, quickReply: Bool = false) -> Data {
        guard !turn.attachments.isEmpty else {
            return userLine(.string(turn.plainText), promptID: turn.promptID, quickReply: quickReply)
        }
        var blocks: [JSONValue] = []
        func appendText(_ text: String) {
            guard !text.isEmpty else { return }
            if case .object(var last)? = blocks.last, last["type"] == .string("text"), case .string(let previous)? = last["text"] {
                last["text"] = .string(previous + text)
                blocks[blocks.count - 1] = .object(last)
            } else {
                blocks.append(.object(["type": .string("text"), "text": .string(text)]))
            }
        }
        // Prepared before the runner got the turn: only bytes already encoded are sent as images, any other is named by path.
        let parts = PromptSegments.namingUnsent(turn.parts) {
            if case .inline? = $0.image { true } else { false }
        }
        for part in parts {
            switch part {
            case .text(let text):
                appendText(text)
            case .image(let attachment):
                guard case .inline(let mediaType, let data)? = attachment.image else { continue }
                blocks.append(.object([
                    "type": .string("image"),
                    "source": .object(["type": .string("base64"), "media_type": .string(mediaType), "data": .string(data.base64EncodedString())]),
                ]))
            }
        }
        return userLine(.array(blocks), promptID: turn.promptID, quickReply: quickReply)
    }

    /// `uuid` makes Claude name the prompt in the result that answers it (`user_message_uuids`).
    /// `quickReply`: a message into the running turn, which Claude also answers at once (`quick_reply`).
    private static func userLine(_ content: JSONValue, promptID: String?, quickReply: Bool = false) -> Data {
        var message: [String: JSONValue] = ["type": .string("user"), "message": .object(["role": .string("user"), "content": content])]
        if let promptID { message["uuid"] = .string(promptID) }
        if quickReply { message["quick_reply"] = .bool(true) }
        return line(.object(message))
    }

    /// The answer to a `can_use_tool` request. `input` is the request's original tool input.
    static func permissionResponse(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data {
        let response: JSONValue = switch decision {
        case .allow:
            .object(["behavior": .string("allow"), "updatedInput": input])
        case .deny(let message):
            .object(["behavior": .string("deny"), "message": .string(message ?? "The user denied this request")])
        case .answers(let answers):
            .object(["behavior": .string("allow"), "updatedInput": .object((input.objectValue ?? [:]).merging(questionInput(answers)) { _, new in new })])
        }
        return controlResponse(requestID: requestID, body: ["subtype": .string("success"), "response": response])
    }

    /// Claude's `AskUserQuestion` answer fields: `answers` (question → answer) and, only when some answer has notes or a
    /// preview, `annotations` (question → `{notes?, preview?}`).
    private static func questionInput(_ answers: [QuestionAnswer]) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "answers": .object(Dictionary(answers.map { ($0.question, JSONValue.string($0.answer)) }) { _, last in last }),
        ]
        let annotations: [(String, JSONValue)] = answers.compactMap { answer in
            var note: [String: JSONValue] = [:]
            if let notes = answer.notes { note["notes"] = .string(notes) }
            if let preview = answer.preview { note["preview"] = .string(preview) }
            return note.isEmpty ? nil : (answer.question, .object(note))
        }
        if !annotations.isEmpty { fields["annotations"] = .object(Dictionary(annotations) { _, last in last }) }
        return fields
    }

    static func controlError(requestID: String, message: String) -> Data {
        controlResponse(requestID: requestID, body: ["subtype": .string("error"), "error": .string(message)])
    }

    /// Claude's `stop_task` control request (recorded in `background-tasks-stop`): it answers a success `control_response` and
    /// the task then reports `killed` in a `task_updated`. The one place that knows how a task is stopped.
    static func stopTask(requestID: String, taskID: String) -> Data {
        line(.object([
            "type": .string("control_request"), "request_id": .string(requestID),
            "request": .object(["subtype": .string("stop_task"), "task_id": .string(taskID)]),
        ]))
    }

    /// Drops message `id` from Claude's queue (#1512): answers `cancelled` false once a turn read it.
    static func cancelMessage(_ id: String, requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("cancel_async_message"), "message_uuid": .string(id)])
    }

    static func interrupt(requestID: String) -> Data {
        line(.object(["type": .string("control_request"), "request_id": .string(requestID), "request": .object(["subtype": .string("interrupt")])]))
    }

    private static func controlRequest(_ requestID: String, _ request: [String: JSONValue]) -> Data {
        line(.object(["type": .string("control_request"), "request_id": .string(requestID), "request": .object(request)]))
    }

    static func initialize(requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("initialize")])
    }

    /// Asks for the plan's usage windows without a turn. `skip_behaviors` leaves out the local transcript scan the
    /// `/usage` dialog adds (slow, unused here). Claude fetches `api/oauth/usage` itself, so no token passes through us.
    static func getUsage(requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("get_usage"), "skip_behaviors": .bool(true)])
    }

    static func getSettings(requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("get_settings")])
    }

    static func setModel(_ model: String, requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("set_model"), "model": .string(model)])
    }

    static func setPermissionMode(_ mode: String, requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("set_permission_mode"), "mode": .string(mode)])
    }

    /// Claude has no `set_effort` request; the effort is a flag setting.
    static func setEffort(_ effort: String, requestID: String) -> Data {
        controlRequest(requestID, ["subtype": .string("apply_flag_settings"), "settings": .object(["effortLevel": .string(effort)])])
    }

    // MARK: Control response payloads

    /// The models an `initialize` answer offers; entries without a `value` are skipped, a missing name shows the value.
    static func catalog(fromInitialize payload: JSONValue) -> [ModelInfo] {
        (payload["models"]?.arrayValue ?? []).compactMap { entry in
            guard let value = entry["value"]?.stringValue else { return nil }
            return ModelInfo(
                value: value,
                resolvedModel: entry["resolvedModel"]?.stringValue,
                displayName: entry["displayName"]?.stringValue ?? value,
                description: entry["description"]?.stringValue,
                effortLevels: entry["supportedEffortLevels"]?.arrayValue?.compactMap(\.stringValue)
            )
        }
    }

    /// The slash command names an `initialize` answer lists (`commands[].name`, without a leading slash; plugin ones are
    /// namespaced like `ptr:issue`): entries without a string name are skipped, and the list goes through
    /// `SlashCommandList.sanitized`. Empty when `commands` is missing or not an array.
    static func commands(fromInitialize payload: JSONValue) -> [String] {
        SlashCommandList.sanitized((payload["commands"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue })
    }

    /// The same list with each command's `description` and `argumentHint` (a missing or non-string one is nil), through
    /// `SlashCommandDetail.sanitized` (a name `commands(fromInitialize:)` skips is dropped here too). Empty without a list.
    static func commandDetails(fromInitialize payload: JSONValue) -> [SlashCommandDetail] {
        SlashCommandDetail.sanitized((payload["commands"]?.arrayValue ?? []).compactMap { entry in
            guard let name = entry["name"]?.stringValue else { return nil }
            return SlashCommandDetail(name: name, description: entry["description"]?.stringValue, argumentHint: entry["argumentHint"]?.stringValue)
        })
    }

    /// The account's plan an `initialize` answer reports (`account.subscriptionType`, kept raw, e.g. `"Claude Pro"`,
    /// after `AccountUsage.sanitizedPlan`); nil when it is missing, not a string, or nothing usable is left.
    static func plan(fromInitialize payload: JSONValue) -> String? {
        guard let raw = payload["account"]?["subscriptionType"]?.stringValue else { return nil }
        return AccountUsage.sanitizedPlan(raw)
    }

    /// The windows of a `get_usage` answer: `rate_limits.five_hour` / `seven_day` carry `utilization` as 0-100 and an ISO 8601
    /// `resets_at`. nil when `rate_limits` is null (API key, no profile scope, or the usage endpoint refused: it answers 429
    /// readily) or holds neither window nor a `model_scoped` list.
    ///
    /// `rate_limits.model_scoped[]` (`display_name`, `utilization`, `resets_at`) are per-model weekly windows; claude filters
    /// the list by the overage-included allowlist itself. Entries without a usable name or utilization are dropped, names
    /// sanitized, at most `AccountUsage.maxModelWindows` kept. Key absent or not an array → `modelWeekly` nil (unknown);
    /// an array, even one with nothing usable → a (possibly empty) list.
    static func usage(fromGetUsage payload: JSONValue) -> ProbedUsage? {
        let limits = payload["rate_limits"]
        let fiveHour = percentWindow(limits?["five_hour"], minutes: fiveHourMinutes)
        let sevenDay = percentWindow(limits?["seven_day"], minutes: sevenDayMinutes)
        let modelWeekly = limits?["model_scoped"]?.arrayValue.map { entries in
            Array(entries.compactMap { entry -> ModelUsageWindow? in
                guard let name = entry["display_name"]?.stringValue.flatMap(AccountUsage.sanitizedModelName),
                      let window = percentWindow(entry, minutes: sevenDayMinutes) else { return nil }
                return ModelUsageWindow(name: name, window: window)
            }.prefix(AccountUsage.maxModelWindows))
        }
        guard fiveHour != nil || sevenDay != nil || modelWeekly != nil else { return nil }
        return ProbedUsage(fiveHour: fiveHour, sevenDay: sevenDay, modelWeekly: modelWeekly)
    }

    private static func percentWindow(_ window: JSONValue?, minutes: Int) -> UsageWindow? {
        guard let percent = window?["utilization"]?.doubleValue else { return nil }
        let resets = window?["resets_at"]?.stringValue.flatMap { string in
            (try? Date(string, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
                ?? (try? Date(string, strategy: .iso8601))
        }
        return UsageWindow(utilization: min(max(percent / 100, 0), 1), resetsAt: resets, durationMinutes: minutes)
    }

    /// The model and effort a `get_settings` answer says are applied.
    static func applied(fromGetSettings payload: JSONValue) -> (model: String?, effort: String?) {
        (payload["applied"]?["model"]?.stringValue, payload["applied"]?["effort"]?.stringValue)
    }

    static func mode(fromInitialize payload: JSONValue) -> String? {
        payload["current_permission_mode"]?.stringValue
    }

    static func mode(fromSetPermissionMode payload: JSONValue) -> String? {
        payload["mode"]?.stringValue
    }

    private static func controlResponse(requestID: String, body: [String: JSONValue]) -> Data {
        var response = body
        response["request_id"] = .string(requestID)
        return line(.object(["type": .string("control_response"), "response": .object(response)]))
    }

    private static func line(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a JSONValue can't fail.
        var data = (try? encoder.encode(value)) ?? Data()
        data.append(0x0A)
        return data
    }
}
