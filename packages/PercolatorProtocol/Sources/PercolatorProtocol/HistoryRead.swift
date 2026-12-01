import Foundation

/// `history.read` (#1150, ADR 0037): a page of one stored conversation as daemon-rendered text excerpts. Names a
/// conversation by `conversationID`, else the newest of `agentID`'s, else the newest of `sessionID`'s; when more than one
/// is given they must agree. At most one of `around`, `before`, `after` (positions, as `HistorySearchHit.position`
/// counts); none = the conversation's newest entries. Decoding is strict: a malformed field fails the request.
public struct HistoryReadParams: Codable, Hashable, Sendable {
    /// Entries per page when `limit` is nil, and the most a page holds.
    public static let defaultLimit = 20
    public static let maxLimit = 50

    public var sessionID: SessionID?
    public var agentID: AgentID?
    public var conversationID: String?
    /// The page holds this position, with entries before and after it.
    public var around: Int?
    /// The page ends just below this position (`HistoryReadPage.earlier` of the page after).
    public var before: Int?
    /// The page starts just above this position (`HistoryReadPage.later` of the page before).
    public var after: Int?
    public var limit: Int?

    public init(
        sessionID: SessionID? = nil, agentID: AgentID? = nil, conversationID: String? = nil, around: Int? = nil,
        before: Int? = nil, after: Int? = nil, limit: Int? = nil
    ) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.conversationID = conversationID
        self.around = around
        self.before = before
        self.after = after
        self.limit = limit
    }
}

/// Who an entry is from.
public enum HistoryReadRole: String, Codable, Hashable, Sendable {
    /// A prompt.
    case user
    /// An agent's reply and its tool calls.
    case assistant
    /// A daemon or provider notice.
    case notice
    /// A newer daemon's role.
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One tool call of a reply: its input and result as text, both cut by the daemon.
public struct HistoryReadTool: Codable, Hashable, Sendable {
    public var name: String
    /// The input's text, cut.
    public var input: String
    /// The result's text, cut; nil when the conversation holds none.
    public var result: String?
    public var isError: Bool?
    /// UTF-8 bytes of input and result the daemon left out.
    public var omittedBytes: Int?

    public init(name: String, input: String, result: String? = nil, isError: Bool? = nil, omittedBytes: Int? = nil) {
        self.name = name
        self.input = input
        self.result = result
        self.isError = isError
        self.omittedBytes = omittedBytes
    }

    private enum CodingKeys: String, CodingKey { case name, input, result, isError, omittedBytes }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        input = (try? container.decodeIfPresent(String.self, forKey: .input)) ?? ""
        result = (try? container.decodeIfPresent(String.self, forKey: .result)) ?? nil
        isError = (try? container.decodeIfPresent(Bool.self, forKey: .isError)) ?? nil
        omittedBytes = (try? container.decodeIfPresent(Int.self, forKey: .omittedBytes)) ?? nil
    }
}

/// One rendered conversation item.
public struct HistoryReadEntry: Codable, Hashable, Sendable {
    public var position: Int
    public var role: HistoryReadRole
    public var time: Date?
    /// The prompt, reply or notice text; cut past the daemon's per-entry cap.
    public var text: String
    public var tools: [HistoryReadTool]?
    /// UTF-8 bytes of `text` the daemon left out.
    public var omittedBytes: Int?

    public init(
        position: Int, role: HistoryReadRole, time: Date? = nil, text: String, tools: [HistoryReadTool]? = nil,
        omittedBytes: Int? = nil
    ) {
        self.position = position
        self.role = role
        self.time = time
        self.text = text
        self.tools = tools
        self.omittedBytes = omittedBytes
    }

    private enum CodingKeys: String, CodingKey { case position, role, time, text, tools, omittedBytes }

    /// Tolerant of what only decorates an entry.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(Int.self, forKey: .position)
        role = try container.decode(HistoryReadRole.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        time = (try? container.decodeIfPresent(Date.self, forKey: .time)) ?? nil
        tools = (try? container.decodeIfPresent([LossyElement<HistoryReadTool>].self, forKey: .tools))?.compactMap(\.value)
        omittedBytes = (try? container.decodeIfPresent(Int.self, forKey: .omittedBytes)) ?? nil
    }
}

/// A page of `history.read`, oldest entry first. Positions without an entry (subagent rows, turn ends) are skipped.
public struct HistoryReadPage: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var sessionID: SessionID
    public var conversationID: String
    /// The agent's open conversation; false: a cleared one.
    public var current: Bool
    /// Rows in the conversation (positions run 0..<total).
    public var total: Int
    public var entries: [HistoryReadEntry]
    /// `before` for the previous page; nil at the conversation's start.
    public var earlier: Int?
    /// `after` for the next page; nil at its end.
    public var later: Int?
    public var sessionName: String?
    public var projectName: String?
    public var archived: Bool?

    public init(
        agentID: AgentID, sessionID: SessionID, conversationID: String, current: Bool, total: Int, entries: [HistoryReadEntry],
        earlier: Int? = nil, later: Int? = nil, sessionName: String? = nil, projectName: String? = nil, archived: Bool? = nil
    ) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.conversationID = conversationID
        self.current = current
        self.total = total
        self.entries = entries
        self.earlier = earlier
        self.later = later
        self.sessionName = sessionName
        self.projectName = projectName
        self.archived = archived
    }

    private enum CodingKeys: String, CodingKey {
        case agentID, sessionID, conversationID, current, total, entries, earlier, later, sessionName, projectName, archived
    }

    /// An entry that doesn't decode drops alone; decorations read nil when malformed.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decode(AgentID.self, forKey: .agentID)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        conversationID = try container.decode(String.self, forKey: .conversationID)
        current = try container.decode(Bool.self, forKey: .current)
        total = try container.decode(Int.self, forKey: .total)
        entries = try container.decode([LossyElement<HistoryReadEntry>].self, forKey: .entries).compactMap(\.value)
        earlier = (try? container.decodeIfPresent(Int.self, forKey: .earlier)) ?? nil
        later = (try? container.decodeIfPresent(Int.self, forKey: .later)) ?? nil
        sessionName = (try? container.decodeIfPresent(String.self, forKey: .sessionName)) ?? nil
        projectName = (try? container.decodeIfPresent(String.self, forKey: .projectName)) ?? nil
        archived = (try? container.decodeIfPresent(Bool.self, forKey: .archived)) ?? nil
    }
}
