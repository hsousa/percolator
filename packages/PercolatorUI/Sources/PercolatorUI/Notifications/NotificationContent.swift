import Foundation
import PercolatorClient
import PercolatorProtocol

public struct NotificationContent: Equatable, Sendable {
    public let host: HostRef
    /// The host's name for a remote host; nil for This Mac (its wording is unchanged).
    public let hostName: String?
    public let sessionID: SessionID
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
        host: HostRef, hostName: String?, sessionID: SessionID, title: String, body: String,
        approval: ApprovalRef? = nil, form: Form = .turn, subtitle: String = "", question: ApprovalRef? = nil
    ) {
        self.question = question
        self.host = host
        self.hostName = hostName
        self.sessionID = sessionID
        self.title = title
        self.body = body
        self.approval = approval
        self.form = form
        self.subtitle = subtitle
    }

    /// Which of a session's notifications this is; each form has its own identifier, so none replaces another's.
    public enum Form: Equatable, Sendable {
        /// The agent's turn notification (waiting, finished, stopped, limits): one per session.
        case turn
        /// A "long build/test job finished" notice (#192).
        case slot
        /// A terminal's OSC 9/777 notification (#194), one per terminal (nil: the daemon named none).
        case terminal(TerminalID?)
        /// A browser site approval is waiting (#321), one per session (a newer one replaces it).
        case site
    }

    public var isSlot: Bool { form == .slot }

    /// One delivered turn notification per session per host: a later one replaces the earlier. Host-qualified, so equal
    /// session ids on two hosts never replace (or remove) each other's; never a pairing's form (`pairing-<id>`).
    /// A slot notice is `<host>|<session>|slot`, a terminal's `<host>|<session>|terminal|<terminal id or none>`.
    public var identifier: String {
        switch form {
        case .turn: Self.identifier(host: host, session: sessionID)
        case .slot: Self.slotIdentifier(host: host, session: sessionID)
        case .terminal(let terminal): Self.terminalIdentifier(host: host, session: sessionID, terminal: terminal)
        case .site: Self.siteIdentifier(host: host, session: sessionID)
        }
    }

    public static func identifier(host: HostRef, session: SessionID) -> String { "\(host.rawValue)|\(session.description)" }

    public static func slotIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|slot" }

    public static func siteIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|site" }

    public static func terminalIdentifier(host: HostRef, session: SessionID, terminal: TerminalID?) -> String {
        terminalPrefix(host: host, session: session) + (terminal?.description ?? "none")
    }

    /// What every terminal notification of the session starts with (terminal ids are open-ended: matched by prefix).
    public static func terminalPrefix(host: HostRef, session: SessionID) -> String {
        identifier(host: host, session: session) + "|terminal|"
    }

    /// What posting this removes first: a turn notification replaces the session's earlier forms (the bare pre-upgrade
    /// id); a slot or terminal notice removes nothing (it replaces only an earlier one of its own, by identifier).
    public var staleIdentifiers: [String] {
        form == .turn ? Self.deliveredIdentifiers(host: host, session: sessionID).filter { $0 != identifier } : []
    }

    /// What reading a session removes by fixed identifier: its turn notification (every form) and its slot notice.
    /// Its terminal notifications are removed by the identifiers the controller tracked (`deliveredTerminals`).
    public static func readIdentifiers(host: HostRef, session: SessionID) -> [String] {
        deliveredIdentifiers(host: host, session: session)
            + [slotIdentifier(host: host, session: session), siteIdentifier(host: host, session: session)]
    }

    /// Whether `identifier` is a terminal notification of the session (any of its terminals).
    public static func isTerminal(_ identifier: String, host: HostRef, session: SessionID) -> Bool {
        identifier.hasPrefix(terminalPrefix(host: host, session: session))
    }

    /// Whether losing the session removes the delivered notification `identifier`: every form, terminal
    /// notifications of any of its terminals included.
    public static func isRead(_ identifier: String, host: HostRef, session: SessionID) -> Bool {
        readIdentifiers(host: host, session: session).contains(identifier)
            || isTerminal(identifier, host: host, session: session)
    }

    /// Every identifier a delivered notification for this session on this host may have: the host-qualified one, and
    /// for This Mac also the bare session id a build from before remote hosts used (only This Mac posted then).
    public static func deliveredIdentifiers(host: HostRef, session: SessionID) -> [String] {
        let qualified = identifier(host: host, session: session)
        return host == .local ? [qualified, session.description] : [qualified]
    }

    /// Whether `identifier` is a session notification of `host` (host-qualified form only: a removed host is always a
    /// remote, and remotes never had the bare form).
    public static func isIdentifier(_ identifier: String, of host: HostRef) -> Bool {
        identifier.hasPrefix("\(host.rawValue)|")
    }

    /// `demo` (`Studio · demo` on a remote) over `main · test --ui finished (waited 5m, ran 10m)`. The daemon doesn't know
    /// the job's exit status: the text never claims success.
    public static func make(
        from notice: SlotFinishedNotice, sessionName: String, projectName: String, host: HostRef, hostName: String?
    ) -> NotificationContent {
        var title = projectName.isEmpty ? sessionName : projectName
        if let hostName { title = "\(hostName) · \(title)" }
        let waited = SlotStatus.age(notice.waited)
        let ran = SlotStatus.age(notice.ran)
        let body = String(localized: "\(sessionName) · \(notice.label) finished (waited \(waited), ran \(ran))", bundle: #bundle)
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notice.sessionID, title: title, body: body, form: .slot
        )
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

    /// What an answer that didn't land leaves (#1130): the host's name over why, in the session's turn notification slot
    /// (replaces the one answered, read with the session), no actions and not live (a tap opens the session; a
    /// reconcile never withdraws it).
    public static func followUp(_ reason: FollowUp, host: HostRef, hostName: String?, session: SessionID) -> NotificationContent {
        let name = hostName ?? String(localized: "This Mac", bundle: #bundle)
        let body = switch reason {
        case .unreachable: String(localized: "Couldn't reach \(name). Tap to answer.", bundle: #bundle)
        case .failed: String(localized: "Couldn't answer on \(name). Tap to answer.", bundle: #bundle)
        case .answered: String(localized: "Already answered elsewhere.", bundle: #bundle)
        case .replyNotSent: String(localized: "Reply not sent: already answered elsewhere.", bundle: #bundle)
        }
        return NotificationContent(host: host, hostName: hostName, sessionID: session, title: name, body: body)
    }

    /// userInfo key marking a notification about a request (#438): `approval`, `question`, `site` or `person`. Only
    /// marked ones are reconciled on connect (`NotificationReconcile`); informational ones never carry it.
    public static let liveKey = "live"

    /// What a click (or an action) hands back (`NotificationClick`, `NotificationAction`).
    public var userInfo: [String: String] {
        var info = [NotificationClick.hostKey: host.rawValue, NotificationClick.sessionKey: sessionID.description]
        if let request = approval ?? question {
            info[NotificationAction.agentKey] = request.agent.description
            info[NotificationAction.requestKey] = request.request
            info[Self.liveKey] = approval != nil ? NotificationReconcile.Live.approval.rawValue : NotificationReconcile.Live.question.rawValue
        } else if form == .site {
            info[Self.liveKey] = NotificationReconcile.Live.site.rawValue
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
            limitKind: notification.limitKind, resetsAt: notification.resetsAt, title: notification.title, body: notification.body))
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

    /// A browser site approval (#321): "Allow <site>?" over the session and project it is for. The site is the daemon's
    /// validated host; tapping opens the session (where the sheet is).
    public static func site(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let text = text(of: notification, hostName: hostName)
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: text.title, body: text.body, form: .site)
    }

    public static func make(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        switch notification.kind {
        case .terminal: return terminal(from: notification, host: host, hostName: hostName)
        case .browserApproval: return site(from: notification, host: host, hostName: hostName)
        default: break
        }
        let text = text(of: notification, hostName: hostName)
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: text.title, body: text.body,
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
        case .browserApproval: .browserApproval
        case .reportedDone: .reportedDone
        case .reportedBlocked: .reportedBlocked
        case .reportedFailed: .reportedFailed
        case .reportedHandoff: .reportedHandoff
        }
    }
}

/// What a clicked notification asks for, read from its userInfo.
public enum NotificationClick: Equatable, Sendable {
    /// Show this session on this host.
    case session(HostSession)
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
        self = .session(HostSession(host: host, session: session))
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
