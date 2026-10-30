import Foundation

/// A prompt the person sent while the agent was busy; the daemon holds it until the turn ends. Added in 33.
public struct QueuedPrompt: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var queuedAt: Date

    public init(id: String, text: String, queuedAt: Date) {
        self.id = id
        self.text = text
        self.queuedAt = queuedAt
    }
}

/// An agent's queued prompts in send order. `paused` is set when the queue is held (the next turn won't start it).
/// Daemon-owned; clients mirror it from the snapshot and `AgentEvent.queueChanged`. Added in 33.
public struct PromptQueue: Codable, Hashable, Sendable {
    /// The most prompts one agent can hold; the daemon refuses more, and a decode keeps only this many.
    public static let maxItems = 20

    /// The most text one agent's queue can hold, in UTF-8 bytes across all its items: the daemon refuses a prompt that would
    /// take the queue past it (`invalidRequest`), and a decode drops each item that would (the others stay). The whole queue
    /// rides every snapshot and `queueChanged` event beside the conversation window (`ConversationWindow.byteBudget`, 4 MiB),
    /// so even encoded at its worst (`maxEncodedBytes`, about 6 MiB) the pair stays well under `FrameCodec.maxFrameLength`.
    public static let maxTotalTextBytes = 1024 * 1024

    /// The longest item id a decode keeps, in UTF-8 bytes (the daemon's ids are 36-byte UUIDs); longer ones are dropped.
    public static let maxIDBytes = 64

    /// The most bytes a queue within the limits can encode to: every text and id byte escaped at 6 bytes (`\u00XX`), plus
    /// each item's keys, quotes and date and the queue's own keys. A reader may refuse anything larger.
    public static let maxEncodedBytes = maxTotalTextBytes * 6 + maxItems * (maxIDBytes * 6 + 128) + 64

    public var items: [QueuedPrompt]
    public var paused: Bool

    public init(items: [QueuedPrompt] = [], paused: Bool = false) {
        self.items = items
        self.paused = paused
    }

    public var isEmpty: Bool { items.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case items, paused
    }

    /// The UTF-8 bytes of all the items' text, which `maxTotalTextBytes` bounds.
    public var textBytes: Int { items.reduce(0) { $0 + $1.text.utf8.count } }

    /// Whether `text` fits beside what the queue holds: one more item, within `maxTotalTextBytes`.
    public func hasRoom(for text: String) -> Bool {
        items.count < Self.maxItems && textBytes + text.utf8.count <= Self.maxTotalTextBytes
    }

    /// Tolerant: missing keys take their defaults, and an item that fails to decode, has an id over `maxIDBytes` or would
    /// take the queue past `maxItems` or `maxTotalTextBytes` is dropped (the others stay, in order).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = (try? container.decodeIfPresent([LossyQueuedPrompt].self, forKey: .items))?.compactMap(\.prompt) ?? []
        var kept = PromptQueue()
        for item in decoded where item.id.utf8.count <= Self.maxIDBytes && kept.hasRoom(for: item.text) {
            kept.items.append(item)
        }
        items = kept.items
        paused = (try? container.decodeIfPresent(Bool.self, forKey: .paused)) ?? false
    }
}

/// Decodes one entry of a queue's list, or none, so a malformed entry doesn't drop the others.
private struct LossyQueuedPrompt: Decodable {
    let prompt: QueuedPrompt?

    init(from decoder: any Decoder) {
        prompt = try? QueuedPrompt(from: decoder)
    }
}

/// Which queued prompt of which agent a request acts on (`agent.queueSendNow`, `agent.queueCancel`, `agent.queueTake`).
public struct QueuedPromptTarget: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var id: String

    public init(agentID: AgentID, id: String) {
        self.agentID = agentID
        self.id = id
    }
}

/// `agent.queueTake`'s answer: the text of the prompt that left the queue, for the composer to edit.
public struct QueueTaken: Codable, Hashable, Sendable {
    public var text: String

    public init(text: String) {
        self.text = text
    }
}
