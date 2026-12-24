import Foundation

/// `session.list` (126, #701, ADR 0012): tool connections only. The calling session's agent lists every live session on its
/// host -> `.sessionDigests`. Metadata only: never a transcript.
public struct SessionListParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID

    public init(sessionID: SessionID) { self.sessionID = sessionID }
}

/// One live session as `session.list` shows it. `git` is set only for the caller's own children.
public struct SessionDigest: Codable, Hashable, Sendable, Identifiable {
    public var id: SessionID
    public var name: String
    public var projectID: ProjectID
    public var projectName: String
    public var status: SessionStatus
    public var outcome: SessionOutcome?
    /// The caller started this session (attached child).
    public var isChild: Bool?
    public var git: GitSummary?
    /// The own model/effort pick of the session's `defaultAgent` (132, #938); nil = none picked (the host/project default applies).
    public var model: String?
    public var effort: String?
    /// Its open agents, in tab order (227, #1454); nil from an older daemon.
    public var agents: [AgentDigest]?

    public init(
        id: SessionID, name: String, projectID: ProjectID, projectName: String, status: SessionStatus, outcome: SessionOutcome? = nil,
        isChild: Bool? = nil, git: GitSummary? = nil, model: String? = nil, effort: String? = nil, agents: [AgentDigest]? = nil
    ) {
        self.agents = agents
        self.model = model
        self.effort = effort
        self.id = id
        self.name = name
        self.projectID = projectID
        self.projectName = projectName
        self.status = status
        self.outcome = outcome
        self.isChild = isChild
        self.git = git
    }

    private enum CodingKeys: String, CodingKey { case id, name, projectID, projectName, status, outcome, isChild, git, model, effort, agents }

    /// Tolerant: the optional extras read nil when malformed.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SessionID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        projectName = try container.decode(String.self, forKey: .projectName)
        status = try container.decode(SessionStatus.self, forKey: .status)
        outcome = (try? container.decodeIfPresent(SessionOutcome.self, forKey: .outcome)) ?? nil
        isChild = (try? container.decodeIfPresent(Bool.self, forKey: .isChild)) ?? nil
        git = (try? container.decodeIfPresent(GitSummary.self, forKey: .git)) ?? nil
        model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? nil
        effort = (try? container.decodeIfPresent(String.self, forKey: .effort)) ?? nil
        agents = (try? container.nestedUnkeyedContainer(forKey: .agents)).map { SessionDigests.lossy(AgentDigest.self, $0) }
    }
}

/// One open agent of a session as `session.list` shows it (227, #1454): what `session.send`'s `toAgent` may name.
public struct AgentDigest: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentID
    /// What its tab says (`Session.name(of:)`); nil = its provider's name shows.
    public var name: String?
    public var provider: ProviderID
    /// Set while a turn is in flight.
    public var turn: AgentTurnState?
    public var outcome: SessionOutcome?
    /// The agent that asked for the list.
    public var isCaller: Bool?
    /// The asking agent added it, so it may close it.
    public var isAddedByCaller: Bool?

    public init(
        id: AgentID, name: String? = nil, provider: ProviderID, turn: AgentTurnState? = nil, outcome: SessionOutcome? = nil,
        isCaller: Bool? = nil, isAddedByCaller: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.turn = turn
        self.outcome = outcome
        self.isCaller = isCaller
        self.isAddedByCaller = isAddedByCaller
    }
}

/// One project added on the host, as `session.list` names it (160, #1132): what a spawn may target.
public struct ProjectDigest: Codable, Hashable, Sendable, Identifiable {
    public var id: ProjectID
    public var name: String

    public init(id: ProjectID, name: String) {
        self.id = id
        self.name = name
    }
}

/// `session.list`'s answer.
public struct SessionDigests: Codable, Hashable, Sendable {
    public var sessions: [SessionDigest]
    /// Every project added on the host (160, #1132, ADR 0034); nil from an older daemon.
    public var projects: [ProjectDigest]?

    public init(sessions: [SessionDigest], projects: [ProjectDigest]? = nil) {
        self.sessions = sessions
        self.projects = projects
    }

    private enum CodingKeys: String, CodingKey { case sessions, projects }

    /// Lossy: an entry that doesn't decode is dropped; a malformed `projects` reads nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = Self.lossy(SessionDigest.self, try container.nestedUnkeyedContainer(forKey: .sessions))
        projects = (try? container.nestedUnkeyedContainer(forKey: .projects)).map { Self.lossy(ProjectDigest.self, $0) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessions, forKey: .sessions)
        try container.encodeIfPresent(projects, forKey: .projects)
    }

    fileprivate static func lossy<T: Decodable>(_ type: T.Type, _ container: UnkeyedDecodingContainer) -> [T] {
        var list = container
        var items: [T] = []
        while !list.isAtEnd {
            if let item = try? list.decode(T.self) { items.append(item) } else if (try? list.decode(DiscardedValue.self)) == nil { break }
        }
        return items
    }

    private struct DiscardedValue: Decodable {
        init(from decoder: any Decoder) throws {}
    }
}

/// `session.send` (126, #701): tool connections only. The calling session's agent (`sessionID`) sends `text` to another
/// live session (`to`) on the same host, or (227, #1454) to another agent of its own (`to` = `sessionID`, `toAgent` required)
/// -> `.sessionSent`.
public struct SessionSendParams: Codable, Hashable, Sendable {
    /// Longest `text` accepted, in UTF-8 bytes.
    public static let maxTextBytes = 64 * 1024

    public var sessionID: SessionID
    public var to: SessionID
    public var text: String
    /// The agent of `to` it is for (225, #1454); nil = its `Session.defaultAgent`.
    public var toAgent: AgentID?

    public init(sessionID: SessionID, to: SessionID, text: String, toAgent: AgentID? = nil) {
        self.toAgent = toAgent
        self.sessionID = sessionID
        self.to = to
        self.text = text
    }
}

/// What became of a `session.send`.
public enum SessionSendStatus: String, Codable, Hashable, Sendable {
    /// The recipient was idle: its turn started.
    case delivered
    /// The recipient is mid-turn: delivered when it settles.
    case queued
    /// The hop guard holds it for the person (`session.messageHeld`); the recipient hears nothing until they release it.
    case held
    /// Unknown value from a newer daemon.
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// `session.send`'s answer.
public struct SessionSent: Codable, Hashable, Sendable {
    public var status: SessionSendStatus
    /// Why a message is held ("more than 3 hops in a chain"), daemon-worded.
    public var reason: String?

    public init(status: SessionSendStatus, reason: String? = nil) {
        self.status = status
        self.reason = reason
    }
}

/// A message the hop guard holds for the person, pushed as `session.messageHeld`; ends with `session.messageHeld.resolved`
/// (its `id`). Texts are the sender's words (information, never the person's), `excerpt` cut to `maxExcerptLength`.
public struct HeldSessionMessage: Codable, Hashable, Sendable, Identifiable {
    public static let maxExcerptLength = 400

    public var id: String
    public var from: SessionID
    public var fromName: String
    public var to: SessionID
    public var toName: String
    public var excerpt: String
    /// Daemon-worded: which limit held it.
    public var reason: String

    public init(id: String, from: SessionID, fromName: String, to: SessionID, toName: String, excerpt: String, reason: String) {
        self.id = id
        self.from = from
        self.fromName = fromName
        self.to = to
        self.toName = toName
        self.excerpt = excerpt
        self.reason = reason
    }
}

/// `session.heldMessage.answer`: person-only -> `.accepted`; unknown id `notFound`. `release` delivers the message, false drops it.
public struct HeldMessageAnswerParams: Codable, Hashable, Sendable {
    public var messageID: String
    public var release: Bool

    public init(messageID: String, release: Bool) {
        self.messageID = messageID
        self.release = release
    }
}
