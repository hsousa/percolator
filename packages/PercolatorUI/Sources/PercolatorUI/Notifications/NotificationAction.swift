import PercolatorClient
import PercolatorProtocol
import UserNotifications

/// What a notification response asks for, read from its action id, userInfo and typed text. Pure, so it is tested
/// without a centre. Ids are shared by every client and pushed notifications (#438, #1130): never change them.
public enum NotificationAction: Equatable, Sendable {
    case open(NotificationClick)
    case respond(host: HostRef, session: SessionID, agent: AgentID, request: String, allow: Bool)
    /// A Reply: `text` to the agent, declining `request` as a composer send does (#930).
    case reply(host: HostRef, session: SessionID, agent: AgentID, request: String, text: String)
    /// A person approval's Allow Once / Deny (#482).
    case answerPerson(host: HostRef, id: String, allow: Bool)

    public static let approvalCategory = "approval"
    public static let questionCategory = "question"
    public static let personCategory = "person"
    public static let allowIdentifier = "approval.allow"
    public static let denyIdentifier = "approval.deny"
    public static let replyIdentifier = "reply"
    public static let personAllowIdentifier = "person.allow"
    public static let personDenyIdentifier = "person.deny"
    public static let agentKey = "agent"
    public static let requestKey = "request"

    /// nil for a dismissal, an unknown action id, or a response missing what it needs (a blank reply included).
    public init?(userInfo: [AnyHashable: Any], actionIdentifier: String, text: String? = nil) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            guard let click = NotificationClick(userInfo: userInfo) else { return nil }
            self = .open(click)
        case Self.allowIdentifier, Self.denyIdentifier:
            guard let (target, agent, request) = Self.request(in: userInfo) else { return nil }
            self = .respond(
                host: target.host, session: target.session, agent: agent, request: request,
                allow: actionIdentifier == Self.allowIdentifier)
        case Self.replyIdentifier:
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let (target, agent, request) = Self.request(in: userInfo) else { return nil }
            self = .reply(host: target.host, session: target.session, agent: agent, request: request, text: text)
        case Self.personAllowIdentifier, Self.personDenyIdentifier:
            guard case .personApproval(let host)? = NotificationClick(userInfo: userInfo),
                  let id = userInfo[NotificationClick.personApprovalKey] as? String, !id.isEmpty else { return nil }
            self = .answerPerson(host: host, id: id, allow: actionIdentifier == Self.personAllowIdentifier)
        default:
            return nil
        }
    }

    /// What the action becomes while the app lock is on (#1130, #432): only a tap on what it is about, nothing answered
    /// before the person unlocks the app.
    public var opening: NotificationAction {
        switch self {
        case .open: self
        case let .respond(host, session, agent, _, _), let .reply(host, session, agent, _, _):
            .open(.session(HostSession(host: host, session: session), agent: agent))
        case let .answerPerson(host, _, _): .open(.personApproval(host))
        }
    }

    /// The session, agent and request a session notification's action answers.
    private static func request(in userInfo: [AnyHashable: Any]) -> (HostSession, AgentID, String)? {
        guard case .session(let target, _)? = NotificationClick(userInfo: userInfo),
              let agent = (userInfo[agentKey] as? String).flatMap(AgentID.init(string:)),
              let request = userInfo[requestKey] as? String, !request.isEmpty else { return nil }
        return (target, agent, request)
    }
}
