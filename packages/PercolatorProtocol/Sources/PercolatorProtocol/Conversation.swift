import Foundation

/// The rendered state of one agent's conversation, built by folding `AgentEvent`s with `apply(_:)`.
/// The daemon and clients run the same fold, so a client can start from a snapshot and apply later events.
public struct Conversation: Codable, Hashable, Sendable {
    public var info: AgentSessionInfo?
    public var items: [ConversationItem]
    /// Tool results by tool-use ID; renderers attach them to the matching `ToolUse` block.
    public var toolResults: [String: ToolResult]
    public var pendingRequests: [PermissionRequest]

    public init(info: AgentSessionInfo? = nil, items: [ConversationItem] = [], toolResults: [String: ToolResult] = [:], pendingRequests: [PermissionRequest] = []) {
        self.info = info
        self.items = items
        self.toolResults = toolResults
        self.pendingRequests = pendingRequests
    }

    private enum CodingKeys: String, CodingKey {
        case info, items, toolResults, pendingRequests
    }

    /// Tolerant: an older peer's snapshot may lack the maps and lists added since.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        info = try container.decodeIfPresent(AgentSessionInfo.self, forKey: .info)
        items = try container.decodeIfPresent([ConversationItem].self, forKey: .items) ?? []
        toolResults = try container.decodeIfPresent([String: ToolResult].self, forKey: .toolResults) ?? [:]
        pendingRequests = try container.decodeIfPresent([PermissionRequest].self, forKey: .pendingRequests) ?? []
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .sessionStarted(let info):
            self.info = info
        case .userMessage(let message):
            items.append(.user(message))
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
        case .toolResult(let result):
            toolResults[result.toolUseID] = result
        case .permissionRequested(let request):
            pendingRequests.removeAll { $0.id == request.id }
            pendingRequests.append(request)
        case .permissionResolved(let resolution):
            pendingRequests.removeAll { $0.id == resolution.requestID }
        case .turnCompleted(let result):
            items.append(.turnResult(result))
            pendingRequests.removeAll()
        case .processExited(let exit):
            items.append(.processExit(exit))
            pendingRequests.removeAll()
        case .unrecognized(let value):
            items.append(.unrecognized(value))
        }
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
        guard case var .assistant(message) = items[itemIndex] else { return }
        while message.blocks.count < blockIndex {
            message.blocks.append(.text(""))
        }
        if blockIndex < message.blocks.count {
            message.blocks[blockIndex] = block
        } else {
            message.blocks.append(block)
        }
        items[itemIndex] = .assistant(message)
    }

    private mutating func appendDelta(_ delta: BlockDelta, inItemAt itemIndex: Int) {
        guard case var .assistant(message) = items[itemIndex] else { return }
        while message.blocks.count <= delta.index {
            message.blocks.append(delta.kind == .text ? .text("") : .thinking(""))
        }
        switch (message.blocks[delta.index], delta.kind) {
        case let (.text(text), .text):
            message.blocks[delta.index] = .text(text + delta.text)
        case let (.thinking(text), .thinking):
            message.blocks[delta.index] = .thinking(text + delta.text)
        default:
            return
        }
        items[itemIndex] = .assistant(message)
    }
}

/// An assistant message as rendered: blocks fill in while streaming and are replaced by final content.
public struct AssistantMessage: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var parentToolUseID: String?
    public var blocks: [ContentBlock]

    public init(id: String, parentToolUseID: String?, blocks: [ContentBlock]) {
        self.id = id
        self.parentToolUseID = parentToolUseID
        self.blocks = blocks
    }
}

/// One entry in a conversation's transcript. Wire form: `{"type": "<case>", "value": <payload>}`;
/// an unknown type decodes as `.unrecognized`.
public enum ConversationItem: Hashable, Sendable {
    case user(UserMessage)
    case assistant(AssistantMessage)
    case turnResult(TurnResult)
    case processExit(ProcessExit)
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
        case .unrecognized(let value): try container.encode("unrecognized", forKey: .type); try container.encode(value, forKey: .value)
        }
    }
}
