import Foundation

/// What a host notification is about. Added in 59 (#177).
public enum NotificationKind: String, Codable, CaseIterable, Sendable {
    case waiting, finished, stopped, limitReached, limitReset
}

/// `notifications.subscribe`: the kinds this connection wants pushed as `notification` envelopes (empty = unsubscribe)
/// and the sessions the client is currently showing (the daemon skips those). Answered `.accepted`; replaces the
/// connection's previous subscription. Added in 59 (#177).
/// Decoding drops unknown and non-string kinds (older/newer peers); a missing `viewing` decodes as `[]`.
public struct NotificationsSubscribeParams: Codable, Hashable, Sendable {
    public var kinds: [NotificationKind]
    public var viewing: [SessionID]

    public init(kinds: [NotificationKind], viewing: [SessionID] = []) {
        self.kinds = kinds
        self.viewing = viewing
    }

    private enum CodingKeys: String, CodingKey {
        case kinds, viewing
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

/// A host event pushed to subscribed connections (`notification` envelope). Carries ids and non-content metadata only.
/// Added in 59 (#177).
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

    public init(
        id: String, sessionID: SessionID, kind: NotificationKind,
        approval: HostNotificationApproval? = nil, limitKind: AgentLimit.Kind? = nil, resetsAt: Date? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.approval = approval
        self.limitKind = limitKind
        self.resetsAt = resetsAt
    }
}
