import Foundation
import PercolatorClient
import PercolatorProtocol

public struct NotificationContent: Equatable, Sendable {
    public let host: HostRef
    /// The host's name for a remote host; nil for This Mac (its wording is unchanged).
    public let hostName: String?
    public let sessionID: SessionID
    /// The agent it is about (ADR 0056); nil: the session or a terminal of it, or an older daemon's.
    public var agentID: AgentID?
    public let title: String
    public let body: String
    /// The tool approval the notification's Allow / Deny answer; nil: no actions.
    public var approval: ApprovalRef?
    /// The question a Reply declines (#438); nil: none (or an approval, which `approval` carries).
    public var question: ApprovalRef?
    public var form: Form = .turn
    /// Names the source under the title; empty: none. Always set for a terminal's: its title is any text the terminal
    /// sent, so alone it could pose as an agent or host notification.
    public var subtitle: String = ""

    public init(
        host: HostRef, hostName: String?, sessionID: SessionID, agentID: AgentID? = nil, title: String, body: String,
        approval: ApprovalRef? = nil, form: Form = .turn, subtitle: String = "", question: ApprovalRef? = nil
    ) {
        self.question = question
        self.host = host
        self.hostName = hostName
        self.sessionID = sessionID
        self.agentID = agentID
        self.title = title
        self.body = body
        self.approval = approval
        self.form = form
        self.subtitle = subtitle
    }

    /// Which of a session's notifications this is; each form has its own identifier, so none replaces another's.
    public enum Form: Equatable, Sendable {
        /// The agent's turn notification (waiting, finished, stopped, limits): one per agent.
        case turn
        /// A "long build/test job finished" notice (#192). No longer posted (#1366: the agent's own turn notification says
        /// it); kept so a session read still removes one an older build delivered.
        case slot
        /// A terminal's OSC 9/777 notification (#194), one per terminal (nil: the daemon named none).
        case terminal(TerminalID?)
    }

    /// One delivered turn notification per agent per host (`<host>|<session>|agent|<id>`; about none, `<host>|<session>`): a
    /// later one replaces the earlier. Host-qualified, so equal session ids on two hosts never replace (or remove) each
    /// other's; never a pairing's form (`pairing-<id>`).
    /// A slot notice is `<host>|<session>|slot`, a terminal's `<host>|<session>|terminal|<terminal id or none>`.
    public var identifier: String {
        switch form {
        case .turn: Self.identifier(host: host, session: sessionID, agent: agentID)
        case .slot: Self.slotIdentifier(host: host, session: sessionID)
        case .terminal(let terminal): Self.terminalIdentifier(host: host, session: sessionID, terminal: terminal)
        }
    }

    public static func identifier(host: HostRef, session: SessionID, agent: AgentID? = nil) -> String {
        "\(host.rawValue)|\(session.description)" + (agent.map { "|agent|\($0.description)" } ?? "")
    }

    public static func slotIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|slot" }

    public static func terminalIdentifier(host: HostRef, session: SessionID, terminal: TerminalID?) -> String {
        identifier(host: host, session: session) + "|terminal|" + (terminal?.description ?? "none")
    }

    /// What posting this removes first: a turn notification replaces the session's earlier forms (the one that names no
    /// agent, the bare pre-upgrade id); a slot or terminal notice removes nothing (it replaces only an earlier one of its own, by identifier).
    public var staleIdentifiers: [String] {
        form == .turn ? Self.deliveredIdentifiers(host: host, session: sessionID, agent: agentID).filter { $0 != identifier } : []
    }

    /// What reading `agent` removes by fixed identifier: its turn notification, the session's own (every form) and the slot
    /// notice; never another agent's.
    /// Its terminal notifications are removed by the identifiers the controller tracked (`deliveredTerminals`).
    public static func readIdentifiers(host: HostRef, session: SessionID, agent: AgentID? = nil) -> [String] {
        deliveredIdentifiers(host: host, session: session, agent: agent)
            + [slotIdentifier(host: host, session: session)]
    }

    /// Whether losing the session removes the delivered notification `identifier`: every form, any of its agents' and
    /// terminals' included.
    public static func isIdentifier(_ identifier: String, of session: SessionID, on host: HostRef) -> Bool {
        readIdentifiers(host: host, session: session).contains(identifier)
            || identifier.hasPrefix(Self.identifier(host: host, session: session) + "|")
    }

    /// Every identifier a delivered turn notification about `agent` may have: its own, the session's (posted when the
    /// daemon names no agent) and, for This Mac, the bare session id a build from before remote hosts used (only This Mac
    /// posted then).
    public static func deliveredIdentifiers(host: HostRef, session: SessionID, agent: AgentID? = nil) -> [String] {
        let own = agent.map { [identifier(host: host, session: session, agent: $0)] } ?? []
        return own + [identifier(host: host, session: session)] + (host == .local ? [session.description] : [])
    }

    /// Whether `identifier` is a session notification of `host` (host-qualified form only: a removed host is always a
    /// remote, and remotes never had the bare form).
    public static func isIdentifier(_ identifier: String, of host: HostRef) -> Bool {
        identifier.hasPrefix("\(host.rawValue)|")
    }

    /// Why an answer from a notification didn't land (#1130).
    public enum FollowUp: Equatable, Sendable {
        /// The host didn't load or ack within the answer's budget.
        case unreachable
        /// The host refused the answer.
        case failed
        /// An Allow / Deny found the request answered elsewhere.
        case answered
        /// A Reply found it answered elsewhere: the text was not sent.
        case replyNotSent
    }

    /// What an answer that didn't land leaves (#1130): the host's name over why, in `agent`'s turn notification slot
    /// (replaces the one answered, read with it), no actions and not live (a tap opens the session; a
    /// reconcile never withdraws it).
    public static func followUp(
        _ reason: FollowUp, host: HostRef, hostName: String?, session: SessionID, agent: AgentID? = nil
    ) -> NotificationContent {
        let name = hostName ?? String(localized: "This Mac", bundle: #bundle)
        let body = switch reason {
        case .unreachable: String(localized: "Couldn't reach \(name). Tap to answer.", bundle: #bundle)
        case .failed: String(localized: "Couldn't answer on \(name). Tap to answer.", bundle: #bundle)
        case .answered: String(localized: "Already answered elsewhere.", bundle: #bundle)
        case .replyNotSent: String(localized: "Reply not sent: already answered elsewhere.", bundle: #bundle)
        }
        return NotificationContent(host: host, hostName: hostName, sessionID: session, agentID: agent, title: name, body: body)
    }

    /// userInfo key marking a notification about a request (#438): `approval`, `question` or `person`. Only
    /// marked ones are reconciled on connect (`NotificationReconcile`); informational ones never carry it.
    public static let liveKey = "live"

    /// What a click (or an action) hands back (`NotificationClick`, `NotificationAction`).
    public var userInfo: [String: String] {
        var info = [NotificationClick.hostKey: host.rawValue, NotificationClick.sessionKey: sessionID.description]
        if let agentID { info[NotificationAction.agentKey] = agentID.description }
        if let request = approval ?? question {
            info[NotificationAction.agentKey] = request.agent.description
            info[NotificationAction.requestKey] = request.request
            info[Self.liveKey] = approval != nil ? NotificationReconcile.Live.approval.rawValue : NotificationReconcile.Live.question.rawValue
        }
        return info
    }

    /// The system category: Allow / Deny / Reply with an `approval`, Reply with a `question`, else none.
    public var categoryIdentifier: String? {
        if approval != nil { return NotificationAction.approvalCategory }
        return question == nil ? nil : NotificationAction.questionCategory
    }

    /// "Approval needed: Bash · touch x" (the detail clipped), or just the tool (`NotificationText`).
    public static func approvalBody(tool: String, detail: String?) -> String { NotificationText.approvalBody(tool: tool, detail: detail) }

    /// "Weekly limit reached. Resets at Wed 3:00 PM." (`NotificationText`).
    public static func limitBody(
        kind: AgentLimit.Kind?, resetsAt: Date?, now: Date = .now,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        NotificationText.limitBody(kind: kind, resetsAt: resetsAt, now: now, locale: locale, timeZone: timeZone)
    }

    /// The words (`NotificationText`, shared with the host's phone pushes) of `notification`.
    static func text(of notification: SessionNotification, hostName: String?) -> NotificationText {
        NotificationText.make(NotificationText.Facts(
            kind: notification.kind.wire, sessionName: notification.sessionName, projectName: notification.projectName,
            hostName: hostName, detail: notification.detail, tool: notification.tool, hasApproval: notification.approval != nil,
            limitKind: notification.limitKind, resetsAt: notification.resetsAt, title: notification.title, body: notification.body,
            agentName: notification.agentName))
    }

    /// A terminal's notification: its own title (else the session's name, else "Terminal") over its body. Both are the
    /// daemon-sanitized text the terminal sent, shown as plain text.
    public static func terminal(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let text = text(of: notification, hostName: hostName)
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: text.title,
            body: text.body, form: .terminal(notification.terminalID), subtitle: text.subtitle
        )
    }

    public static func make(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        switch notification.kind {
        case .terminal: return terminal(from: notification, host: host, hostName: hostName)
        default: break
        }
        let text = text(of: notification, hostName: hostName)
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, agentID: notification.agentID, title: text.title, body: text.body,
            approval: notification.approval, question: notification.approval == nil ? notification.question : nil
        )
    }
}

extension SessionNotification.Kind {
    /// The host's kind this one mirrors.
    var wire: NotificationKind {
        switch self {
        case .waiting: .waiting
        case .finished: .finished
        case .stopped: .stopped
        case .limitReached: .limitReached
        case .limitReset: .limitReset
        case .terminal: .terminal
        case .reportedDone: .reportedDone
        case .reportedBlocked: .reportedBlocked
        case .reportedFailed: .reportedFailed
        case .reportedHandoff: .reportedHandoff
        case .mergeQueueConsent: .mergeQueueConsent
        case .mergeQueuePaused: .mergeQueuePaused
        case .mergeQueueReturned: .mergeQueueReturned
        }
    }
}

/// What a clicked notification asks for, read from its userInfo.
public enum NotificationClick: Equatable, Sendable {
    /// Show this session on this host, on `agent`'s tab when the notification is about one.
    case session(HostSession, agent: AgentID? = nil)
    /// Show this (This Mac's) pairing request's prompt.
    case pairing(String)
    /// Show this host, whose window then presents its pending person approval (#492).
    case personApproval(HostRef)

    public static let hostKey = "host"
    public static let sessionKey = "session"
    public static let pairingKey = "pairing"
    public static let personApprovalKey = "personApproval"

    /// nil for anything that isn't ours. A session notification without a readable host (delivered by a build from
    /// before remote hosts) is This Mac's: only This Mac posted then.
    public init?(userInfo: [AnyHashable: Any]) {
        if let pairing = userInfo[Self.pairingKey] as? String {
            self = .pairing(pairing)
            return
        }
        if userInfo[Self.personApprovalKey] is String {
            guard let host = (userInfo[Self.hostKey] as? String).flatMap(HostRef.init(rawValue:)) else { return nil }
            self = .personApproval(host)
            return
        }
        guard let raw = userInfo[Self.sessionKey] as? String, let session = SessionID(string: raw) else { return nil }
        let host = (userInfo[Self.hostKey] as? String).flatMap(HostRef.init(rawValue:)) ?? .local
        let agent = (userInfo[NotificationAction.agentKey] as? String).flatMap(AgentID.init(string:))
        self = .session(HostSession(host: host, session: session), agent: agent)
    }
}

/// A device asking to pair with this Mac (the local daemon's pending pairing).
public struct PairingNotificationContent: Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }

    /// Never a session notification's form (`<host>|<session>`), so a pairing never replaces a session's notification.
    public var identifier: String { Self.identifier(for: id) }

    public static func identifier(for id: String) -> String { "pairing-\(id)" }

    /// What a click hands back (`NotificationClick.pairing`).
    public var userInfo: [String: String] { [NotificationClick.pairingKey: id] }

    public static func make(from info: PairingInfo) -> PairingNotificationContent {
        // The daemon already sanitized the name (`DeviceName.sanitized`).
        let device = info.deviceName ?? String(localized: "A device", bundle: #bundle)
        return PairingNotificationContent(
            id: info.id,
            title: String(localized: "Device pairing request", bundle: #bundle),
            body: String(localized: "\(device) wants to connect. Code \(info.code).", bundle: #bundle)
        )
    }
}
