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
    public var form: Form = .turn
    /// Names the source under the title; empty: none. Always set for a terminal's: its title is any text the terminal
    /// sent, so alone it could pose as an agent or host notification.
    public var subtitle: String = ""

    public init(
        host: HostRef, hostName: String?, sessionID: SessionID, title: String, body: String,
        approval: ApprovalRef? = nil, form: Form = .turn, subtitle: String = ""
    ) {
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

    /// What a click hands back (`NotificationClick`).
    public var userInfo: [String: String] {
        var info = [NotificationClick.hostKey: host.rawValue, NotificationClick.sessionKey: sessionID.description]
        if let approval {
            info[NotificationAction.agentKey] = approval.agent.description
            info[NotificationAction.requestKey] = approval.request
        }
        return info
    }

    /// The system category carrying Allow / Deny; set only with an `approval`.
    public var categoryIdentifier: String? { approval == nil ? nil : NotificationAction.approvalCategory }

    /// "Approval needed: Bash · touch x" (the detail clipped), or just the tool.
    public static func approvalBody(tool: String, detail: String?) -> String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return String(localized: "Approval needed: \(tool)", bundle: #bundle)
        }
        let short = detail.count > 120 ? String(detail.prefix(120)) + "…" : detail
        return String(localized: "Approval needed: \(tool) · \(short)", bundle: #bundle)
    }

    /// "Blocked: Needs the key", or "Blocked." without a summary. The summary is the daemon's trimmed one-liner.
    static func reportBody(_ state: String, summary: String?) -> String {
        guard let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else { return state + "." }
        return "\(state): \(summary)"
    }

    /// "Weekly limit reached. Resets at Wed 3:00 PM.": the reset time as the banner gives it (the weekday when it
    /// isn't today), two sentences localised separately.
    public static func limitBody(
        kind: AgentLimit.Kind?, resetsAt: Date?, now: Date = .now,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let reached = switch kind {
        case .session: String(localized: "Session limit reached.", bundle: #bundle)
        case .weekly: String(localized: "Weekly limit reached.", bundle: #bundle)
        case .other, nil: String(localized: "Usage limit reached.", bundle: #bundle)
        }
        guard let resetsAt else { return reached }
        let time = LimitBannerModel.absolute(resetsAt, now: now, locale: locale, timeZone: timeZone)
        return reached + " " + String(localized: "Resets at \(time).", bundle: #bundle)
    }

    /// A terminal's notification: its own title (else the session's name, else "Terminal") over its body. Both are the
    /// daemon-sanitized text the terminal sent, shown as plain text.
    public static func terminal(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let supplied = [notification.title, notification.sessionName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        var title = supplied ?? String(localized: "Terminal", bundle: #bundle)
        let name = notification.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        var subtitle = name.isEmpty ? String(localized: "Terminal", bundle: #bundle) : String(localized: "\(name) · Terminal", bundle: #bundle)
        if let hostName {
            title = "\(hostName) · \(title)"
            subtitle = "\(hostName) · \(subtitle)"
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title,
            body: notification.body ?? "", form: .terminal(notification.terminalID), subtitle: subtitle
        )
    }

    /// A browser site approval (#321): "Allow <site>?" over the session and project it is for. The site is the daemon's
    /// validated host; tapping opens the session (where the sheet is).
    public static func site(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let site = notification.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var title = site.isEmpty ? String(localized: "Allow this site?", bundle: #bundle) : String(localized: "Allow \(site)?", bundle: #bundle)
        let name = notification.sessionName
        var body = notification.projectName.isEmpty ? name : "\(name) · \(notification.projectName)"
        if let hostName {
            title = "\(hostName) · \(title)"
            body = "\(hostName) · \(body)"
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title, body: body, form: .site)
    }

    public static func make(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        var title = notification.projectName.isEmpty
            ? notification.sessionName : "\(notification.projectName) · \(notification.sessionName)"
        if let hostName { title = "\(hostName) · \(title)" }
        let body: String
        switch notification.kind {
        case .waiting:
            body = notification.approval != nil
                ? approvalBody(tool: notification.tool ?? String(localized: "a tool", bundle: #bundle), detail: notification.detail)
                : String(localized: "Waiting for you.", bundle: #bundle)
        case .finished: body = String(localized: "Finished.", bundle: #bundle)
        case .stopped: body = notification.detail ?? String(localized: "Stopped.", bundle: #bundle)
        case .limitReached: body = limitBody(kind: notification.limitKind, resetsAt: notification.resetsAt)
        case .limitReset: body = String(localized: "Limit reset. You can continue.", bundle: #bundle)
        case .reportedDone: body = reportBody(String(localized: "Done", bundle: #bundle), summary: notification.body)
        case .reportedBlocked: body = reportBody(String(localized: "Blocked", bundle: #bundle), summary: notification.body)
        case .reportedFailed: body = reportBody(String(localized: "Failed", bundle: #bundle), summary: notification.body)
        case .reportedHandoff: body = reportBody(String(localized: "Your turn", bundle: #bundle), summary: notification.body)
        case .terminal: return terminal(from: notification, host: host, hostName: hostName)
        case .browserApproval: return site(from: notification, host: host, hostName: hostName)
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title, body: body,
            approval: notification.approval
        )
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
