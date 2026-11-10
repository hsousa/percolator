import PercolatorClient
import PercolatorProtocol
import UserNotifications

/// What a notification response asks for, read from its action id and userInfo. Pure, so it is tested without a centre.
public enum NotificationAction: Equatable, Sendable {
    case open(NotificationClick)
    case respond(host: HostRef, session: SessionID, agent: AgentID, request: String, allow: Bool)

    public static let approvalCategory = "approval"
    public static let allowIdentifier = "approval.allow"
    public static let denyIdentifier = "approval.deny"
    public static let agentKey = "agent"
    public static let requestKey = "request"

    /// nil for a dismissal, an unknown action id, or a response missing what it needs.
    public init?(userInfo: [AnyHashable: Any], actionIdentifier: String) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            guard let click = NotificationClick(userInfo: userInfo) else { return nil }
            self = .open(click)
        case Self.allowIdentifier, Self.denyIdentifier:
            guard case .session(let target)? = NotificationClick(userInfo: userInfo),
                  let agent = (userInfo[Self.agentKey] as? String).flatMap(AgentID.init(string:)),
                  let request = userInfo[Self.requestKey] as? String, !request.isEmpty else { return nil }
            self = .respond(
                host: target.host, session: target.session, agent: agent, request: request,
                allow: actionIdentifier == Self.allowIdentifier)
        default:
            return nil
        }
    }
}
