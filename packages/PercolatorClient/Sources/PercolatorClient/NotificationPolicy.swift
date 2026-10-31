import Foundation
import PercolatorProtocol

/// Something worth telling the person about a session: it needs them, finished, or stopped.
public struct SessionNotification: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case waiting, finished, stopped, limitReached, limitReset }

    public let sessionID: SessionID
    public let kind: Kind
    public let sessionName: String
    public let projectName: String
    /// The exit message for `.stopped`.
    public let detail: String?
    /// When the limit resets, for `.limitReached` (nil when unknown).
    public let resetsAt: Date?
    /// Which limit was reached, for `.limitReached`.
    public let limitKind: AgentLimit.Kind?

    public init(
        sessionID: SessionID, kind: Kind, sessionName: String, projectName: String, detail: String?, resetsAt: Date? = nil,
        limitKind: AgentLimit.Kind? = nil
    ) {
        self.resetsAt = resetsAt
        self.limitKind = limitKind
        self.sessionID = sessionID
        self.kind = kind
        self.sessionName = sessionName
        self.projectName = projectName
        self.detail = detail
    }
}

/// Which session changes become notifications. Pure, so the rules (and the suppression for what the person is looking at)
/// are tested without a notification centre.
public enum NotificationPolicy {
    /// Notifications for what changed from `previous` to `current`. nil `previous` is the first snapshot: it is the
    /// baseline, never news. A session absent from `previous` is baseline too. Sessions in `viewing` (shown in the key
    /// window of the active app) are never notified: the person is looking at them. `now` decides whether a limit is still in
    /// force; a session with one posts no `finished` (the limit notice stands in for it, even when the limit came in an
    /// earlier snapshot than the turn's end). A limit that goes from set to cleared with no turn started in between is a
    /// reset (the daemon clears it on a timer at `resetsAt`, or when the next turn starts). A reset needs the limit to have
    /// been in force at `previousAt` (when `previous` was taken; nil is `now`), so it is one `limitReached` announced and a
    /// client whose clock runs ahead of the daemon's never posts a reset with no reached before it; the agent that carried
    /// the limit to still be in the session (a removed agent is no reset), the session not running a turn, and its
    /// `lastActivityAt` not advanced since `previous` (a turn bumps it, even one that started and ended within one snapshot).
    public static func notifications(
        from previous: [SessionID: Session]?, at previousAt: Date? = nil, to current: [SessionID: Session], projects: [Project],
        viewing: Set<SessionID>, now: Date
    ) -> [SessionNotification] {
        guard let previous else { return [] }
        let previousAt = previousAt ?? now
        let projectNames = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // A home is named after its project: it reads "<project> · Home", not the project's name twice.
        let homes = Dictionary(projects.map { ($0.id, $0.homeSessionID) }, uniquingKeysWith: { first, _ in first })
        var result: [SessionNotification] = []
        for (id, session) in current where !viewing.contains(id) && session.status != .archived {
            guard let before = previous[id] else { continue }
            func make(_ kind: SessionNotification.Kind, detail: String? = nil, resetsAt: Date? = nil, limitKind: AgentLimit.Kind? = nil) -> SessionNotification {
                SessionNotification(
                    sessionID: id, kind: kind, sessionName: homes[session.projectID] == id ? String(localized: "Home") : session.name, projectName: projectNames[session.projectID] ?? "",
                    detail: detail, resetsAt: resetsAt, limitKind: limitKind
                )
            }
            if session.status == .waiting, before.status != .waiting {
                result.append(make(.waiting))
            } else if let limit = session.activeLimit(at: now), before.activeLimit(at: now) == nil {
                // Before `finished`: a turn that ends on a limit also sets `unread`, and the limit is the news.
                result.append(make(.limitReached, resetsAt: limit.resetsAt, limitKind: limit.kind))
            } else if session.unread, !before.unread, session.activeLimit(at: now) == nil {
                result.append(make(.finished))
            } else if session.status == .stopped, before.status != .stopped {
                result.append(make(.stopped, detail: session.agents.compactMap { $0.lastExit?.message }.first))
            } else if Self.limitWasCleared(from: before, to: session, activeAt: previousAt) {
                result.append(make(.limitReset))
            }
        }
        return result.sorted { ($0.sessionName, $0.sessionID.description) < ($1.sessionName, $1.sessionID.description) }
    }

    private static func isTurnActive(_ status: SessionStatus) -> Bool {
        status == .running || status == .waiting || status == .creating
    }

    /// An agent that carried a limit in force at `date` is still in the session and carries none now, and no turn ran in
    /// between (a turn clears the limit too, and bumps `lastActivityAt` at its start and end, even when both land in one
    /// snapshot).
    private static func limitWasCleared(from before: Session, to session: Session, activeAt date: Date) -> Bool {
        guard !isTurnActive(session.status), session.lastActivityAt <= before.lastActivityAt else { return false }
        return before.agents.contains { old in
            old.limit?.isActive(at: date) == true && session.agents.contains { $0.id == old.id && $0.limit == nil }
        }
    }
}
