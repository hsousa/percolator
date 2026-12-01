import Foundation

/// `history.search` (#870): full-text search over the host's stored conversations. At most one of `projectID`,
/// `sessionID`, `agentID` narrows it; none = the whole host. Decoding is strict: a malformed scope fails the request,
/// never widens it.
public struct HistorySearchParams: Codable, Hashable, Sendable {
    /// Longest `query`, in characters.
    public static let maxQueryLength = 256
    /// Hits per page when `limit` is nil, and the most a page holds.
    public static let defaultLimit = 30
    public static let maxLimit = 100

    /// Whitespace-separated terms, each a literal substring, all required. Terms of one or two characters only narrow
    /// what longer ones find.
    public var query: String
    public var projectID: ProjectID?
    public var sessionID: SessionID?
    public var agentID: AgentID?
    public var limit: Int?
    /// `HistorySearchResults.nextCursor` of the previous page of the same query and scope.
    public var cursor: String?

    public init(
        query: String, projectID: ProjectID? = nil, sessionID: SessionID? = nil, agentID: AgentID? = nil,
        limit: Int? = nil, cursor: String? = nil
    ) {
        self.query = query
        self.projectID = projectID
        self.sessionID = sessionID
        self.agentID = agentID
        self.limit = limit
        self.cursor = cursor
    }
}

/// Where a hit matched.
public enum HistorySearchRole: String, Codable, Hashable, Sendable {
    /// A prompt.
    case user
    /// An agent's reply text.
    case assistant
    /// A tool call's name or input.
    case tool
    /// A newer daemon's role.
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One matched range of a snippet, in UTF-16 code units.
public struct HistorySearchMatch: Codable, Hashable, Sendable {
    public var start: Int
    public var length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }
}

/// One matching conversation row.
public struct HistorySearchHit: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var sessionID: SessionID
    public var conversationID: String
    /// The agent's open conversation: `position` is an index `agent.history` and `Conversation.baseIndex` count by.
    /// False: a cleared one.
    public var current: Bool
    /// The row's absolute index in its conversation.
    public var position: Int
    public var role: HistorySearchRole
    public var time: Date?
    /// One line of the matched text, with `…` where it is cut.
    public var snippet: String
    /// In order, not overlapping; empty when the match can't be located in the snippet.
    public var matches: [HistorySearchMatch]
    /// The session's and its project's names when the hit was answered, and whether the session is archived (#1150).
    /// Nil from an older daemon, or when malformed.
    public var sessionName: String?
    public var projectName: String?
    public var archived: Bool?

    public init(
        agentID: AgentID, sessionID: SessionID, conversationID: String, current: Bool, position: Int,
        role: HistorySearchRole, time: Date?, snippet: String, matches: [HistorySearchMatch], sessionName: String? = nil,
        projectName: String? = nil, archived: Bool? = nil
    ) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.conversationID = conversationID
        self.current = current
        self.position = position
        self.role = role
        self.time = time
        self.snippet = snippet
        self.matches = matches
        self.sessionName = sessionName
        self.projectName = projectName
        self.archived = archived
    }

    private enum CodingKeys: String, CodingKey {
        case agentID, sessionID, conversationID, current, position, role, time, snippet, matches, sessionName, projectName, archived
    }

    /// Tolerant of what only decorates a hit: a bad time reads as none, bad matches as none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        conversationID = try container.decode(String.self, forKey: .conversationID)
        current = try container.decode(Bool.self, forKey: .current)
        position = try container.decode(Int.self, forKey: .position)
        role = try container.decode(HistorySearchRole.self, forKey: .role)
        time = (try? container.decodeIfPresent(Date.self, forKey: .time)) ?? nil
        snippet = try container.decode(String.self, forKey: .snippet)
        matches = (try? container.decodeIfPresent([HistorySearchMatch].self, forKey: .matches)) ?? []
        sessionName = (try? container.decodeIfPresent(String.self, forKey: .sessionName)) ?? nil
        projectName = (try? container.decodeIfPresent(String.self, forKey: .projectName)) ?? nil
        archived = (try? container.decodeIfPresent(Bool.self, forKey: .archived)) ?? nil
    }
}

/// A page of hits, best match first, then newest. Relevance weighs the whole history, so rows written between two pages
/// can move older hits across their boundary: a client appending pages drops hits it already has.
public struct HistorySearchResults: Codable, Hashable, Sendable {
    public var hits: [HistorySearchHit]
    /// Present when more hits follow.
    public var nextCursor: String?

    public init(hits: [HistorySearchHit], nextCursor: String? = nil) {
        self.hits = hits
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey { case hits, nextCursor }

    /// A hit that doesn't decode drops alone.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hits = try container.decode([Lossy].self, forKey: .hits).compactMap(\.hit)
        nextCursor = (try? container.decodeIfPresent(String.self, forKey: .nextCursor)) ?? nil
    }

    private struct Lossy: Decodable {
        var hit: HistorySearchHit?

        init(from decoder: any Decoder) throws {
            hit = try? HistorySearchHit(from: decoder)
        }
    }
}
