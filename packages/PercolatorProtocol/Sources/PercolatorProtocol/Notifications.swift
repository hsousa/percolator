import Foundation

/// What a host notification is about. Added in 59 (#177).
public enum NotificationKind: String, Codable, CaseIterable, Sendable {
    case waiting, finished, stopped, limitReached, limitReset
    /// A terminal asked for attention via OSC 9 / OSC 777. Added in 61 (#194).
    case terminal
    /// An agent's browser tool waits for a site approval. Added in 77 (#321).
    case browserApproval
    /// The session's agent reported its outcome (`session.report`); each replaces that turn's `finished`. Added in 122 (#698).
    case reportedDone, reportedBlocked, reportedFailed
    /// The session's agent handed the next step to the person (`SessionOutcomeState.handoff`). Added in 159 (#1120).
    case reportedHandoff
    /// The merge queue (ADR 0061), its words in `body`: it waits for the person's approval, it stands still, or it gave work
    /// back to a session that can't take it. Added in 235 (#1591).
    case mergeQueueConsent, mergeQueuePaused, mergeQueueReturned
    /// A test push (`push.test`, 162, #1131): only phone pushes carry it, never a `notification` envelope or the policy.
    /// Phones never filter it by kind group (mute still applies).
    case test
}

/// `notifications.subscribe`: the kinds this connection wants pushed as `notification` envelopes (empty = unsubscribe)
/// and the sessions the client is currently showing (the daemon skips those). Answered `.accepted`; replaces the
/// connection's previous subscription. Added in 59 (#177).
/// Decoding drops unknown and non-string kinds (older/newer peers); a missing `viewing` decodes as `[]`.
/// `viewingAgents` (226, #1454): of those sessions, the agents whose tabs show; the others' news is still pushed. Nil (an
/// older client): every agent of them.
public struct NotificationsSubscribeParams: Codable, Hashable, Sendable {
    public var kinds: [NotificationKind]
    public var viewing: [SessionID]
    public var viewingAgents: [AgentID]?

    public init(kinds: [NotificationKind], viewing: [SessionID] = [], viewingAgents: [AgentID]? = nil) {
        self.kinds = kinds
        self.viewing = viewing
        self.viewingAgents = viewingAgents
    }

    /// `viewed` in a stable order, so an equal one makes equal params.
    public init(kinds: [NotificationKind], viewed: ViewedAgents) {
        self.init(
            kinds: kinds, viewing: viewed.sessions.sorted { $0.description < $1.description },
            viewingAgents: viewed.agents?.sorted { $0.description < $1.description })
    }

    /// What the client shows.
    public var viewed: ViewedAgents { ViewedAgents(sessions: Set(viewing), agents: viewingAgents.map(Set.init)) }

    private enum CodingKeys: String, CodingKey {
        case kinds, viewing, viewingAgents
    }

    /// Decodes one kind string or `nil` for an unknown string or a non-string.
    private struct LossyKind: Decodable {
        let kind: NotificationKind?

        init(from decoder: any Decoder) throws {
            let raw = try? decoder.singleValueContainer().decode(String.self)
            kind = raw.flatMap(NotificationKind.init(rawValue:))
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kinds = try container.decode([LossyKind].self, forKey: .kinds).compactMap(\.kind)
        viewing = try container.decodeIfPresent([SessionID].self, forKey: .viewing) ?? []
        // Strict: a malformed list read as "every agent" would silence news.
        viewingAgents = try container.decodeIfPresent([AgentID].self, forKey: .viewingAgents)
    }
}

/// What a client shows (ADR 0056): some sessions and, of them, the agents whose tabs are on screen (nil: every agent). THE
/// rule for whose news is read, shared by the daemon and its clients.
public struct ViewedAgents: Hashable, Sendable, ExpressibleByArrayLiteral {
    public var sessions: Set<SessionID>
    public var agents: Set<AgentID>?

    public init(sessions: Set<SessionID>, agents: Set<AgentID>? = nil) {
        self.sessions = sessions
        self.agents = agents
    }

    /// Whole sessions.
    public init(arrayLiteral sessions: SessionID...) { self.init(sessions: Set(sessions)) }

    /// Whether `agent`'s news in `session` is on screen; `agent` nil (a terminal's, an older daemon's): the session's.
    public func covers(_ session: SessionID, agent: AgentID?) -> Bool {
        guard sessions.contains(session) else { return false }
        guard let agent, let agents else { return true }
        return agents.contains(agent)
    }
}

/// The pending approval a `waiting` notification refers to.
public struct HostNotificationApproval: Codable, Hashable, Sendable {
    public let agent: AgentID
    public let request: String

    public init(agent: AgentID, request: String) {
        self.agent = agent
        self.request = request
    }
}

/// A host event pushed to subscribed connections (`notification` envelope). Carries ids and metadata; the only content
/// is `title`/`body` of a `terminal` notification (daemon-sanitized terminal-supplied text) and the `title` of a
/// `browserApproval` (the site host, daemon-validated). Added in 59 (#177).
public struct HostNotification: Codable, Hashable, Sendable {
    /// Unique per notification (UUID string).
    public let id: String
    public let sessionID: SessionID
    public let kind: NotificationKind
    /// Set for `waiting`.
    public let approval: HostNotificationApproval?
    /// Set for `limitReached`/`limitReset`.
    public let limitKind: AgentLimit.Kind?
    public let resetsAt: Date?
    /// Set for `terminal`. Added in 61 (#194).
    public let terminalID: TerminalID?
    /// Set for `terminal`: sanitized plain text from the terminal, nil when it sent none. Added in 61 (#194). For
    /// `browserApproval`: the site host (77, #321).
    public let title: String?
    public let body: String?
    /// The agent it is about; nil for `terminal` and `browserApproval`, and from a daemon before 225 (#1454).
    public let agentID: AgentID?

    public init(
        id: String, sessionID: SessionID, kind: NotificationKind,
        approval: HostNotificationApproval? = nil, limitKind: AgentLimit.Kind? = nil, resetsAt: Date? = nil,
        terminalID: TerminalID? = nil, title: String? = nil, body: String? = nil, agentID: AgentID? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.approval = approval
        self.limitKind = limitKind
        self.resetsAt = resetsAt
        self.terminalID = terminalID
        self.title = title
        self.body = body
        self.agentID = agentID
    }
}
