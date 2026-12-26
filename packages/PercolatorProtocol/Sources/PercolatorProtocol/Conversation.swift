import Foundation

/// The rendered state of one agent's conversation, built by folding `AgentEvent`s with `apply(_:)`.
/// The daemon and clients run the same fold, so a client can start from a snapshot and apply later events.
public struct Conversation: Codable, Hashable, Sendable {
    public var info: AgentSessionInfo?
    public var items: [ConversationItem]
    /// Tool results by tool-use ID; renderers attach them to the matching `ToolUse` block.
    public var toolResults: [String: ToolResult]
    public var pendingRequests: [PermissionRequest]
    /// Absolute index of `items[0]` in the agent's whole conversation. A client holding only the newest items (a snapshot
    /// window) has a positive base, and prepending an older page lowers it. Not encoded: the wire carries it as
    /// `ConversationSnapshot.firstIndex` and `AgentHistoryPage.firstIndex`.
    public var baseIndex: Int
    /// The turn `items` starts inside, when its prompt is older (#1610). Not encoded, like `baseIndex`: the wire carries
    /// it as `ConversationSnapshot.cutTurn` and `AgentHistoryPage.cutTurn`.
    public var cutTurn: CutTurn?
    /// Subagents and background commands, ordered by start. Added in 24.
    public var tasks: [AgentTask]
    public static let maxTasks = 200
    /// Prompts waiting for the agent's next turn; nil when none. Added in 33.
    public var queue: PromptQueue?
    /// What each running tool call is doing (`AgentEvent.toolActivity`), by tool-use ID; live state, never an item. An entry
    /// goes when its tool's result arrives or the turn ends. Added in 97 (#586).
    public var toolActivity: [String: ToolActivity]
    /// Tool calls tracked at once; reports for more are dropped (a turn runs a handful in parallel).
    public static let maxToolActivity = 64
    /// Set while the agent compacts the conversation (`AgentEvent.compaction`); nil otherwise. Live state, never an item.
    /// Cleared by the end event, turn end, exit and clear. Added in 128 (#910).
    public var compaction: CompactionActivity?

    public init(
        info: AgentSessionInfo? = nil, items: [ConversationItem] = [], toolResults: [String: ToolResult] = [:],
        pendingRequests: [PermissionRequest] = [], tasks: [AgentTask] = [], queue: PromptQueue? = nil,
        toolActivity: [String: ToolActivity] = [:], compaction: CompactionActivity? = nil, baseIndex: Int = 0,
        cutTurn: CutTurn? = nil
    ) {
        self.info = info
        self.items = items
        self.toolResults = toolResults
        self.pendingRequests = pendingRequests
        self.tasks = tasks
        self.queue = queue
        self.toolActivity = toolActivity
        self.compaction = compaction
        self.baseIndex = baseIndex
        self.cutTurn = cutTurn
    }

    private enum CodingKeys: String, CodingKey {
        case info, items, toolResults, pendingRequests, tasks, queue, toolActivity, compaction
    }

    /// Tolerant: an older peer's snapshot may lack the maps and lists added since.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        info = try container.decodeIfPresent(AgentSessionInfo.self, forKey: .info)
        items = try container.decodeIfPresent([ConversationItem].self, forKey: .items) ?? []
        toolResults = try container.decodeIfPresent([String: ToolResult].self, forKey: .toolResults) ?? [:]
        pendingRequests = try container.decodeIfPresent([PermissionRequest].self, forKey: .pendingRequests) ?? []
        tasks = (try? container.decodeIfPresent([LossyTask].self, forKey: .tasks))?.compactMap(\.task) ?? []
        queue = (try? container.decodeIfPresent(PromptQueue.self, forKey: .queue)).flatMap { $0.isEmpty ? nil : $0 }
        toolActivity = (try? container.decodeIfPresent([String: ToolActivity].self, forKey: .toolActivity)) ?? [:]
        compaction = (try? container.decodeIfPresent(CompactionActivity.self, forKey: .compaction)).flatMap { $0.active ? $0 : nil }
        baseIndex = 0
    }

    /// `toolActivity` is omitted while empty, so an idle conversation encodes as it did before 97.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(info, forKey: .info)
        try container.encode(items, forKey: .items)
        try container.encode(toolResults, forKey: .toolResults)
        try container.encode(pendingRequests, forKey: .pendingRequests)
        try container.encode(tasks, forKey: .tasks)
        try container.encodeIfPresent(queue, forKey: .queue)
        if !toolActivity.isEmpty { try container.encode(toolActivity, forKey: .toolActivity) }
        try container.encodeIfPresent(compaction, forKey: .compaction)
    }

    /// Puts an older page in front of the items. `toolResults` only fills in results this conversation doesn't have.
    /// `baseIndex` may go below 0: a daemon that loaded a transcript's recent part first numbers it from 0 and the older
    /// part below (#648). The caller checks that the page joins (`AgentSession.loadOlder`).
    /// `cutTurn`: the turn the page itself starts inside.
    public mutating func prepend(_ older: [ConversationItem], toolResults olderResults: [String: ToolResult], cutTurn: CutTurn? = nil) {
        self.cutTurn = cutTurn
        items.insert(contentsOf: older, at: 0)
        baseIndex -= older.count
        toolResults.merge(olderResults) { current, _ in current }
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .sessionStarted(var info):
            // Live `system/init` carries no effort: keep one an earlier header had (`Agent.effective` is the source).
            if info.effort == nil { info.effort = self.info?.effort }
            self.info = info
        case .userMessage(let message):
            items.append(.user(message))
            // A delivered message the turn just read (#1512): its row takes over from its queue entry at once.
            if var queue, queue.items.contains(where: { $0.id == message.id }) {
                queue.items.removeAll { $0.id == message.id }
                self.queue = queue.isEmpty ? nil : queue
            }
        case .quickReply(let reply):
            setQuickReply(reply)
        case .messageStarted(let start):
            _ = assistantIndex(start.messageID, parentToolUseID: start.parentToolUseID)
        case .blockStarted(let start):
            let index = assistantIndex(start.messageID, parentToolUseID: nil)
            setBlock(start.block, at: start.index, inItemAt: index)
        case .blockDelta(let delta):
            let index = assistantIndex(delta.messageID, parentToolUseID: nil)
            appendDelta(delta, inItemAt: index)
        case .assistantBlocks(let final):
            let index = assistantIndex(final.messageID, parentToolUseID: final.parentToolUseID)
            for (offset, block) in final.blocks.enumerated() {
                setBlock(block, at: final.startIndex + offset, inItemAt: index)
            }
            if let sentAt = final.sentAt {
                modifyAssistant(at: index) { if $0.sentAt == nil { $0.sentAt = sentAt } }
            }
        case .toolResult(let result):
            toolResults[result.toolUseID] = result
            toolActivity[result.toolUseID] = nil
        case .permissionRequested(let request):
            pendingRequests.removeAll { $0.id == request.id }
            pendingRequests.append(request)
        case .permissionResolved(let resolution):
            pendingRequests.removeAll { $0.id == resolution.requestID }
        case .turnCompleted(let result):
            items.append(.turnResult(result))
            pendingRequests.removeAll()
            toolActivity.removeAll()
            compaction = nil
        case .processExited(let exit):
            items.append(.processExit(exit))
            pendingRequests.removeAll()
            toolActivity.removeAll()
            compaction = nil
        case .unrecognized(let value):
            items.append(.unrecognized(value))
        case .notice(let notice):
            items.append(.notice(notice))
        case .toolActivity(let activity):
            noteActivity(activity)
        case .compaction(let activity):
            compaction = activity.active ? activity : nil
        case .truncated(let notice):
            // The daemon couldn't send this event; keep a visible marker where it would have gone. A resubscribe
            // (fresh snapshot) shows the real content.
            items.append(.unrecognized(.object([
                "type": .string("truncated"), "kind": .string(notice.kind), "size": .number(Double(notice.size)),
            ])))
        case .streamDropped:
            // A stream notice, not conversation content.
            break
        case .limitReached:
            // State lives on `Agent.limit`; the transcript keeps the turn's result.
            break
        case .taskUpdated(let task):
            upsert(task)
        case .queueChanged(let queue):
            self.queue = queue.isEmpty ? nil : queue
        case .conversationCleared:
            // A new Claude session in the same tab: nothing of the old conversation stays (`info` included; clients that
            // want the command list keep their own copy, see `AgentSession.slashCommands`).
            self = Conversation()
        }
    }

    /// Merges a report into the tool's entry: a nil field keeps what is known, a check that ended is forgotten, an entry
    /// with nothing left goes. A tool that already has its result (a late heartbeat) and a new tool past
    /// `maxToolActivity` are ignored.
    private mutating func noteActivity(_ report: ToolActivity) {
        let id = report.toolUseID
        guard toolResults[id] == nil else { return }
        let known = toolActivity[id]
        guard known != nil || toolActivity.count < Self.maxToolActivity else { return }
        var merged = known ?? ToolActivity(toolUseID: id)
        if let elapsed = report.elapsedSeconds { merged.elapsedSeconds = elapsed }
        if let checking = report.checkingPermission { merged.checkingPermission = checking ? true : nil }
        toolActivity[id] = merged.elapsedSeconds == nil && merged.checkingPermission == nil ? nil : merged
    }

    /// The newest prompt with the reply's id gets it (a later reply replaces it); one that isn't here is dropped.
    private mutating func setQuickReply(_ reply: QuickReply) {
        guard let index = items.lastIndex(where: { if case let .user(message) = $0 { message.id == reply.messageID } else { false } }),
              case var .user(message) = items[index] else { return }
        message.quickReply = QuickReply.capped(reply.text)
        items[index] = .user(message)
    }

    private mutating func upsert(_ task: AgentTask) {
        if let index = tasks.firstIndex(where: { $0.key == task.key }) {
            tasks[index] = task
            return
        }
        tasks.insert(task, at: tasks.lastIndex { $0.startedAt <= task.startedAt }.map { $0 + 1 } ?? 0)
        if tasks.count > Self.maxTasks { tasks.remove(at: tasks.firstIndex { !$0.isRunning } ?? 0) }
    }

    /// Index of the assistant message `id`, appending an empty one if it isn't there yet.
    private mutating func assistantIndex(_ id: String, parentToolUseID: String?) -> Int {
        // Streaming only ever touches recent messages, so search from the end.
        if let index = items.lastIndex(where: { if case let .assistant(message) = $0 { message.id == id } else { false } }) {
            return index
        }
        items.append(.assistant(AssistantMessage(id: id, parentToolUseID: parentToolUseID, blocks: [])))
        return items.count - 1
    }

    private mutating func setBlock(_ block: ContentBlock, at blockIndex: Int, inItemAt itemIndex: Int) {
        modifyAssistant(at: itemIndex) { message in
            while message.blocks.count < blockIndex {
                message.blocks.append(.text(""))
            }
            if blockIndex < message.blocks.count {
                message.blocks[blockIndex] = block
            } else {
                message.blocks.append(block)
            }
        }
    }

    private mutating func appendDelta(_ delta: BlockDelta, inItemAt itemIndex: Int) {
        // A kind from a newer peer is ignored (it used to leave the message untouched too).
        guard delta.kind == .text || delta.kind == .thinking else { return }
        modifyAssistant(at: itemIndex) { message in
            while message.blocks.count <= delta.index {
                message.blocks.append(delta.kind == .text ? .text("") : .thinking(""))
            }
            // Take the block out so its string is referenced once, then grow it in place.
            var block = message.blocks[delta.index]
            message.blocks[delta.index] = .other("")
            switch delta.kind {
            case .text:
                if case var .text(text) = block {
                    block = .other("")
                    text += delta.text
                    block = .text(text)
                }
            case .thinking:
                if case var .thinking(text) = block {
                    block = .other("")
                    text += delta.text
                    block = .thinking(text)
                }
            case .unknown:
                // Unreachable (the guard above returns for `.unknown`); here for exhaustiveness.
                break
            }
            message.blocks[delta.index] = block
        }
    }

    /// Edits the assistant message at `index` in place: the slot is emptied first, so the message's blocks array isn't
    /// shared with `items` and Swift mutates it without copying.
    private mutating func modifyAssistant(at index: Int, _ body: (inout AssistantMessage) -> Void) {
        guard case var .assistant(message) = items[index] else { return }
        items[index] = .unrecognized(.null)
        body(&message)
        items[index] = .assistant(message)
    }
}

/// Decodes one task of a snapshot's list, or none, so a malformed entry doesn't drop the others.
private struct LossyTask: Decodable {
    let task: AgentTask?

    init(from decoder: any Decoder) {
        task = try? AgentTask(from: decoder)
    }
}

/// An assistant message as rendered: blocks fill in while streaming and are replaced by final content.
public struct AssistantMessage: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var parentToolUseID: String?
    public var blocks: [ContentBlock]
    /// When Claude wrote the message (its transcript line's `timestamp`), or when the daemon sent a prompt; nil from older
    /// peers and while a reply streams.
    public var sentAt: Date?

    public init(id: String, parentToolUseID: String?, blocks: [ContentBlock], sentAt: Date? = nil) {
        self.id = id
        self.parentToolUseID = parentToolUseID
        self.blocks = blocks
        self.sentAt = sentAt
    }
}

/// One entry in a conversation's transcript. Wire form: `{"type": "<case>", "value": <payload>}`;
/// an unknown type decodes as `.unrecognized`.
public enum ConversationItem: Hashable, Sendable {
    case user(UserMessage)
    case assistant(AssistantMessage)
    case turnResult(TurnResult)
    case processExit(ProcessExit)
    /// An informational or warning line from the agent CLI (`AgentEvent.notice`). Added in 47.
    case notice(AgentNotice)
    case unrecognized(JSONValue)
}

extension ConversationItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, value
    }

    public init(from decoder: any Decoder) throws {
        do {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            switch type {
            case "user": self = .user(try container.decode(UserMessage.self, forKey: .value))
            case "assistant": self = .assistant(try container.decode(AssistantMessage.self, forKey: .value))
            case "turnResult": self = .turnResult(try container.decode(TurnResult.self, forKey: .value))
            case "processExit": self = .processExit(try container.decode(ProcessExit.self, forKey: .value))
            case "notice": self = .notice(try container.decode(AgentNotice.self, forKey: .value))
            case "unrecognized": self = .unrecognized(try container.decode(JSONValue.self, forKey: .value))
            default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown item \(type)")
            }
        } catch {
            self = .unrecognized(try JSONValue(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .user(let value): try container.encode("user", forKey: .type); try container.encode(value, forKey: .value)
        case .assistant(let value): try container.encode("assistant", forKey: .type); try container.encode(value, forKey: .value)
        case .turnResult(let value): try container.encode("turnResult", forKey: .type); try container.encode(value, forKey: .value)
        case .processExit(let value): try container.encode("processExit", forKey: .type); try container.encode(value, forKey: .value)
        case .notice(let value): try container.encode("notice", forKey: .type); try container.encode(value, forKey: .value)
        case .unrecognized(let value): try container.encode("unrecognized", forKey: .type); try container.encode(value, forKey: .value)
        }
    }
}
