import Foundation

/// Why the daemon sent a prompt on the agent's behalf (an agent's `session_compact`, #1333). Daemon-set only: a prompt from
/// a person or a tool request never carries one. Unknown values decode as nil (an ordinary prompt). Added in 187.
public enum PromptOrigin: String, Codable, Hashable, Sendable {
    /// The `/compact` prompt of a compaction the agent asked for: no user row, its notice says the agent asked.
    case agentCompaction
    /// The prompt after that compaction, carrying the agent's `next`: no user row, the compaction notice shows `next`.
    case agentFollowUp
}

/// Where a message sent while a turn runs goes (#1512). Unknown values decode as nil (`afterTurn`). Added in 216.
public enum PromptDelivery: String, Codable, Hashable, Sendable {
    /// Into the running turn, when the agent takes it (`Agent.deliversMidTurn`); otherwise it queues.
    case now
    /// Into the queue, for after the turn.
    case afterTurn

    /// Whether `text` may go into a running turn: not a slash command (`/name`, arguments on any line), which the provider
    /// runs only as a turn of its own. A path (`/usr/bin …`) is a message.
    public static func takes(_ text: String) -> Bool {
        let trimmed = text.drop { $0.isWhitespace }
        guard trimmed.first == "/" else { return true }
        let name = trimmed.dropFirst().prefix { !$0.isWhitespace }
        return name.isEmpty || !name.allSatisfy { $0.isLetter || $0.isNumber || ":-_.".contains($0) }
    }
}

/// A provider's short answer to a message delivered into a running turn, said before the turn reads it (#1512).
public struct QuickReply: Codable, Hashable, Sendable {
    /// The most text a reply keeps, in UTF-8 bytes: replies ride the queue beside its text (`PromptQueue.maxEncodedBytes`).
    public static let maxTextBytes = 4096

    /// The message it answers (`UserMessage.id`, `QueuedPrompt.id`).
    public var messageID: String
    public var text: String

    public init(messageID: String, text: String) {
        self.messageID = messageID
        self.text = text
    }

    /// `text` cut to `maxTextBytes` on a character boundary.
    public static func capped(_ text: String) -> String {
        guard text.utf8.count > maxTextBytes else { return text }
        var kept = ""
        var bytes = 0
        for character in text {
            bytes += character.utf8.count
            if bytes > maxTextBytes { break }
            kept.append(character)
        }
        return kept
    }
}

/// A prompt the person sent while the agent was busy; the daemon holds it until the turn ends. Added in 33.
public struct QueuedPrompt: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var queuedAt: Date
    /// Added in 53 (#130); `info` filled by the daemon. Decode drops malformed entries and keeps ≤ `maxPerPrompt`.
    public var attachments: [PromptAttachment]?
    /// Added in 187 (#1333): set by the daemon for an agent-requested compaction's prompts; nil for every other prompt.
    public var origin: PromptOrigin?
    /// Added in 187: on an `agentCompaction` prompt, the agent's `next` (what the compaction notice shows); else nil.
    public var next: String?
    /// Added in 216 (#1512): the message went to the provider for the running turn, which hasn't read it yet; nil for one
    /// that waits for the turn to end.
    public var delivered: Bool?
    /// Added in 216: the provider's answer to a delivered message (`QuickReply.text`).
    public var quickReply: String?
    /// Added in 250 (#1644): the page notes the message was made from (`UserMessage.notes`).
    public var notes: PromptNotes?

    public var isDelivered: Bool { delivered == true }

    public init(
        id: String, text: String, queuedAt: Date, attachments: [PromptAttachment]? = nil, origin: PromptOrigin? = nil, next: String? = nil,
        delivered: Bool? = nil, quickReply: String? = nil, notes: PromptNotes? = nil
    ) {
        self.notes = notes
        self.id = id
        self.text = text
        self.queuedAt = queuedAt
        self.attachments = attachments
        self.origin = origin
        self.next = next
        self.delivered = delivered
        self.quickReply = quickReply
    }

    private enum CodingKeys: String, CodingKey { case id, text, queuedAt, attachments, origin, next, delivered, quickReply, notes }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        queuedAt = try container.decode(Date.self, forKey: .queuedAt)
        attachments = container.decodeLossyAttachments(forKey: .attachments)
        origin = (try? container.decodeIfPresent(PromptOrigin.self, forKey: .origin)) ?? nil
        next = (try? container.decodeIfPresent(String.self, forKey: .next)) ?? nil
        delivered = (try? container.decodeIfPresent(Bool.self, forKey: .delivered)) ?? nil
        quickReply = ((try? container.decodeIfPresent(String.self, forKey: .quickReply)) ?? nil).map(QuickReply.capped)
        notes = (try? container.decodeIfPresent(PromptNotes.self, forKey: .notes)) ?? nil
    }

    /// What counts toward `PromptQueue.maxTotalTextBytes`: the text and what the notes hold beside it.
    var textBytes: Int { text.utf8.count + (notes?.textBytes ?? 0) }
}

/// An agent's queued prompts in send order. `paused` is set when the queue is held (the next turn won't start it).
/// Daemon-owned; clients mirror it from the snapshot and `AgentEvent.queueChanged`. Added in 33.
public struct PromptQueue: Codable, Hashable, Sendable {
    /// The most prompts one agent can hold; the daemon refuses more, and a decode keeps only this many.
    public static let maxItems = 20

    /// The most text one agent's queue can hold, in UTF-8 bytes across all its items: the daemon refuses a prompt that would
    /// take the queue past it (`invalidRequest`), and a decode drops each item that would (the others stay). The whole queue
    /// rides every snapshot and `queueChanged` event beside the conversation window (`ConversationWindow.byteBudget`, 4 MiB),
    /// so even encoded at its worst (`maxEncodedBytes`, about 7 MiB with attachments) the pair stays well under `FrameCodec.maxFrameLength`.
    public static let maxTotalTextBytes = 1024 * 1024

    /// The longest item id a decode keeps, in UTF-8 bytes (the daemon's ids are 36-byte UUIDs); longer ones are dropped.
    public static let maxIDBytes = 64

    /// The most bytes a queue within the limits can encode to: every text and id byte escaped at 6 bytes (`\u00XX`), plus
    /// each item's keys, quotes and date and the queue's own keys, each note's keys and numbers, plus each item's attachments at worst (every name and MIME
    /// byte escaped at 6, a 64-byte id, ~200 bytes of keys and numbers). A reader may refuse anything larger.
    static let maxAttachmentEncodedBytes = 64 + (AttachmentLimits.maxNameBytes + AttachmentLimits.maxMimeTypeBytes) * 6 + 200
    static let maxNoteOverheadBytes = 1000
    public static let maxEncodedBytes = maxTotalTextBytes * 6 + maxItems * (maxIDBytes * 6 + 160 + QuickReply.maxTextBytes * 6)
        + maxItems * PromptNotes.maxNotes * maxNoteOverheadBytes
        + maxItems * AttachmentLimits.maxPerPrompt * maxAttachmentEncodedBytes + 64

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
    public var textBytes: Int { items.reduce(0) { $0 + $1.textBytes } }

    /// Whether `text` (with `notes`) fits beside what the queue holds: one more item, within `maxTotalTextBytes`.
    public func hasRoom(for text: String, notes: PromptNotes? = nil) -> Bool {
        items.count < Self.maxItems && textBytes + text.utf8.count + (notes?.textBytes ?? 0) <= Self.maxTotalTextBytes
    }

    /// Tolerant: missing keys take their defaults, and an item that fails to decode, has an id over `maxIDBytes` or would
    /// take the queue past `maxItems` or `maxTotalTextBytes` is dropped (the others stay, in order).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = (try? container.decodeIfPresent([LossyQueuedPrompt].self, forKey: .items))?.compactMap(\.prompt) ?? []
        var kept = PromptQueue()
        for item in decoded where item.id.utf8.count <= Self.maxIDBytes && kept.hasRoom(for: item.text, notes: item.notes) {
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
    /// Added in 216 (#1512), read by `agent.queueSendNow` only: true delivers the prompt into the running turn; nil
    /// interrupts the turn for it.
    public var deliver: Bool?

    public init(agentID: AgentID, id: String, deliver: Bool? = nil) {
        self.agentID = agentID
        self.id = id
        self.deliver = deliver
    }
}

/// `agent.queueTake`'s answer: the text of the prompt that left the queue, for the composer to edit.
public struct QueueTaken: Codable, Hashable, Sendable {
    public var text: String
    /// The taken prompt's attachments (with `info`), for the composer's strip. Added in 53 (#130).
    public var attachments: [PromptAttachment]?

    public init(text: String, attachments: [PromptAttachment]? = nil) {
        self.text = text
        self.attachments = attachments
    }
}
