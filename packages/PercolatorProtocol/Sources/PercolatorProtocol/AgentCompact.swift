import Foundation

/// `agent.compact` (119, #905): compact the agent's conversation, as a turn queued behind the one running (never mid-turn).
/// `focus` is what the summary should keep (<= `maxFocusLength`); `minTokens`: compact only when the context is at least that
/// big (the answer says what the context holds either way). `next` (187, #1333, <= `maxNextLength`): what the agent does once
/// compacted; with it a follow-up prompt carries the agent on, without it nothing follows and the agent goes idle.
public struct AgentCompactParams: Codable, Hashable, Sendable {
    /// Longest `focus` the daemon accepts, in characters.
    public static let maxFocusLength = 2000
    /// Longest `next` the daemon accepts, in characters.
    public static let maxNextLength = 1000

    public var agentID: AgentID
    public var focus: String?
    public var minTokens: Int?
    public var next: String?

    public init(agentID: AgentID, focus: String? = nil, minTokens: Int? = nil, next: String? = nil) {
        self.agentID = agentID
        self.focus = focus
        self.minTokens = minTokens
        self.next = next
    }

    private enum CodingKeys: String, CodingKey { case agentID, focus, minTokens, next }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        focus = try? container.decodeIfPresent(String.self, forKey: .focus)
        minTokens = try? container.decodeIfPresent(Int.self, forKey: .minTokens)
        next = (try? container.decodeIfPresent(String.self, forKey: .next)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentID, forKey: .agentID)
        try container.encodeIfPresent(focus, forKey: .focus)
        try container.encodeIfPresent(minTokens, forKey: .minTokens)
        try container.encodeIfPresent(next, forKey: .next)
    }
}

/// `agent.compact`'s answer: whether a compaction is now queued (`false`: the context was below `minTokens`, or one was
/// already queued) and the tokens the context held when asked (nil: not known yet).
public struct AgentCompactResult: Codable, Hashable, Sendable {
    public var queued: Bool
    public var contextTokens: Int?
    /// Set when nothing was queued: `small` (below `minTokens`) or `alreadyQueued`. Unknown values decode as nil.
    public var skipped: Skipped?

    public enum Skipped: String, Codable, Hashable, Sendable {
        case small
        case alreadyQueued
    }

    public init(queued: Bool, contextTokens: Int? = nil, skipped: Skipped? = nil) {
        self.queued = queued
        self.contextTokens = contextTokens
        self.skipped = skipped
    }

    private enum CodingKeys: String, CodingKey { case queued, contextTokens, skipped }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        queued = try container.decode(Bool.self, forKey: .queued)
        contextTokens = (try? container.decodeIfPresent(Int.self, forKey: .contextTokens)).flatMap { $0 >= 0 ? $0 : nil }
        skipped = (try? container.decodeIfPresent(String.self, forKey: .skipped)).flatMap(Skipped.init(rawValue:))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(queued, forKey: .queued)
        try container.encodeIfPresent(contextTokens, forKey: .contextTokens)
        try container.encodeIfPresent(skipped, forKey: .skipped)
    }
}
