import Foundation

/// A host notification's words (#177): THE text both the Mac's banners (PercolatorUI `NotificationContent`) and a
/// host's phone pushes (#1126, ADR 0033) show, so a push never says it differently. Pure.
public struct NotificationText: Equatable, Sendable {
    public var title: String
    public var body: String
    /// Names the source under the title; empty: none. Always set for a terminal's (its title is any text the terminal
    /// sent, so alone it could pose as an agent or host notification).
    public var subtitle: String

    public init(title: String, body: String, subtitle: String = "") {
        self.title = title
        self.body = body
        self.subtitle = subtitle
    }

    /// What the words are made of: the notification and the names its reader resolves.
    public struct Facts: Equatable, Sendable {
        public var kind: NotificationKind
        public var sessionName: String
        public var projectName: String
        /// The host's name for a remote host (prefixes the title); nil for This Mac.
        public var hostName: String?
        /// `stopped`: the exit message; `waiting` on an approval: the request's short detail; `waiting` on a question
        /// (#438): the question's own wording.
        public var detail: String?
        /// `waiting` on an approval: its tool.
        public var tool: String?
        /// `waiting` carries an approval (else it is a question or any other wait).
        public var hasApproval: Bool
        public var limitKind: AgentLimit.Kind?
        public var resetsAt: Date?
        /// `terminal`: the terminal's sanitized title; `browserApproval`: the site.
        public var title: String?
        /// `terminal`: the terminal's sanitized body; `reported*`: the summary.
        public var body: String?
        /// The agent's name, when its session has several (ADR 0056).
        public var agentName: String?

        public init(
            kind: NotificationKind, sessionName: String, projectName: String, hostName: String? = nil, detail: String? = nil,
            tool: String? = nil, hasApproval: Bool = false, limitKind: AgentLimit.Kind? = nil, resetsAt: Date? = nil,
            title: String? = nil, body: String? = nil, agentName: String? = nil
        ) {
            self.kind = kind
            self.sessionName = sessionName
            self.projectName = projectName
            self.hostName = hostName
            self.detail = detail
            self.tool = tool
            self.hasApproval = hasApproval
            self.limitKind = limitKind
            self.resetsAt = resetsAt
            self.title = title
            self.body = body
            self.agentName = agentName
        }

        /// `notification`'s facts with names and details from `session` (the host's or the mirror's current state): the
        /// `stopped` exit message is its agent's (an older daemon names none: the first one's); a `waiting` approval's tool and detail come from its agent while
        /// that agent still holds the request, else none.
        public init(_ notification: HostNotification, session: Session, projectName: String, hostName: String?) {
            let pending = notification.approval.flatMap { approval in
                session.agents.first { $0.id == approval.agent }?.pendingRequest.flatMap { $0.requestID == approval.request ? $0 : nil }
            }
            // A wait on a question (#438): its own wording.
            let question = notification.kind == .waiting && notification.approval == nil
                ? session.pendingRequest(of: notification.agentID).flatMap { $0.request.kind == .question ? $0.request : nil } : nil
            let detail: String? = switch notification.kind {
            case .stopped:
                session.agents.lazy.filter { notification.agentID == nil || $0.id == notification.agentID }.compactMap { $0.lastExit?.message }.first
            case .waiting: pending?.detail ?? question?.detail
            case .finished, .limitReached, .limitReset, .terminal, .browserApproval, .reportedDone, .reportedBlocked, .reportedFailed,
                .reportedHandoff, .mergeQueueConsent, .mergeQueuePaused, .mergeQueueReturned, .test: nil
            }
            self.init(
                kind: notification.kind, sessionName: session.name, projectName: projectName, hostName: hostName, detail: detail,
                tool: pending?.tool, hasApproval: notification.approval != nil, limitKind: notification.limitKind,
                resetsAt: notification.resetsAt, title: notification.title, body: notification.body,
                agentName: session.agents.count > 1 ? notification.agentID.flatMap(session.name(of:)) : nil)
        }
    }

    /// A test push's words (`push.test`, #1131): it names the host that sent it.
    public static func test(hostName: String) -> NotificationText {
        NotificationText(
            title: String(localized: "Test notification from \(hostName)"),
            body: String(localized: "Notifications from this Mac reach this device."))
    }

    /// The words for `facts`; a limit's reset time is said as of `now` in `locale`/`timeZone`.
    public static func make(
        _ facts: Facts, now: Date = .now, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> NotificationText {
        switch facts.kind {
        case .terminal: return terminal(facts)
        case .browserApproval: return site(facts)
        case .test: return test(hostName: facts.hostName ?? "")
        default: break
        }
        var title = facts.projectName.isEmpty ? facts.sessionName : "\(facts.projectName) · \(facts.sessionName)"
        if let agentName = facts.agentName { title += " · \(agentName)" }
        if let hostName = facts.hostName { title = "\(hostName) · \(title)" }
        let body: String = switch facts.kind {
        case .waiting where facts.hasApproval: approvalBody(tool: facts.tool ?? String(localized: "a tool"), detail: facts.detail)
        case .waiting: questionBody(facts.detail)
        case .finished: String(localized: "Finished.")
        case .stopped: facts.detail ?? String(localized: "Stopped.")
        case .limitReached: limitBody(kind: facts.limitKind, resetsAt: facts.resetsAt, now: now, locale: locale, timeZone: timeZone)
        case .limitReset: String(localized: "Limit reset. You can continue.")
        case .reportedDone: reportBody(String(localized: "Done"), summary: facts.body)
        case .reportedBlocked: reportBody(String(localized: "Blocked"), summary: facts.body)
        case .reportedFailed: reportBody(String(localized: "Failed"), summary: facts.body)
        case .reportedHandoff: reportBody(String(localized: "Your turn"), summary: facts.body)
        case .mergeQueueConsent: queueBody(String(localized: "Merge queue needs your approval"), detail: facts.body)
        case .mergeQueuePaused: queueBody(String(localized: "Merge queue paused"), detail: facts.body)
        case .mergeQueueReturned: queueBody(String(localized: "Not landed"), detail: facts.body)
        case .terminal, .browserApproval, .test: ""
        }
        return NotificationText(title: title, body: body)
    }

    /// "Approval needed: Bash · touch x" (the detail clipped), or just the tool.
    public static func approvalBody(tool: String, detail: String?) -> String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return String(localized: "Approval needed: \(tool)")
        }
        let short = detail.count > 120 ? String(detail.prefix(120)) + "…" : detail
        return String(localized: "Approval needed: \(tool) · \(short)")
    }

    /// The agent's own question (#438), else "Waiting for you.".
    public static func questionBody(_ question: String?) -> String {
        guard let question = question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty else {
            return String(localized: "Waiting for you.")
        }
        return question
    }

    /// "Blocked: Needs the key", or "Blocked." without a summary. The summary is the daemon's trimmed one-liner.
    public static func reportBody(_ state: String, summary: String?) -> String {
        guard let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else { return state + "." }
        return "\(state): \(summary)"
    }

    /// "Merge queue paused: main fails its own checks", or the state alone.
    static func queueBody(_ state: String, detail: String?) -> String { reportBody(state, summary: detail) }

    /// "Weekly limit reached. Resets at Wed 3:00 PM.": the reset time as the banner gives it (`resetTime`), two
    /// sentences localised separately.
    public static func limitBody(
        kind: AgentLimit.Kind?, resetsAt: Date?, now: Date = .now,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let reached = switch kind {
        case .session: String(localized: "Session limit reached.")
        case .weekly: String(localized: "Weekly limit reached.")
        case .other, nil: String(localized: "Usage limit reached.")
        }
        guard let resetsAt else { return reached }
        let time = resetTime(resetsAt, now: now, locale: locale, timeZone: timeZone)
        return reached + " " + String(localized: "Resets at \(time).")
    }

    /// The time alone for a reset later today, else with the weekday (a weekly reset is days away). The limit banner
    /// says it the same way.
    public static func resetTime(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
        if !calendar.isDate(date, inSameDayAs: now) { style = style.weekday(.abbreviated) }
        return date.formatted(style)
    }

    /// A terminal's: its own title (else the session's name, else "Terminal") over its body, the source as subtitle.
    /// Both are the daemon-sanitized text the terminal sent, shown as plain text.
    static func terminal(_ facts: Facts) -> NotificationText {
        let supplied = [facts.title, facts.sessionName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        var title = supplied ?? String(localized: "Terminal")
        let name = facts.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        var subtitle = name.isEmpty ? String(localized: "Terminal") : String(localized: "\(name) · Terminal")
        if let hostName = facts.hostName {
            title = "\(hostName) · \(title)"
            subtitle = "\(hostName) · \(subtitle)"
        }
        return NotificationText(title: title, body: facts.body ?? "", subtitle: subtitle)
    }

    /// A browser site approval (#321): "Allow <site>?" over the session and project it is for.
    static func site(_ facts: Facts) -> NotificationText {
        let site = facts.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var title = site.isEmpty ? String(localized: "Allow this site?") : String(localized: "Allow \(site)?")
        var body = facts.projectName.isEmpty ? facts.sessionName : "\(facts.sessionName) · \(facts.projectName)"
        if let hostName = facts.hostName {
            title = "\(hostName) · \(title)"
            body = "\(hostName) · \(body)"
        }
        return NotificationText(title: title, body: body)
    }
}
