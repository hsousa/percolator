import Foundation
import PercolatorProtocol

/// Something worth telling the person about a session: it needs them, finished, or stopped.
public struct SessionNotification: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case waiting, finished, stopped }

    public let sessionID: SessionID
    public let kind: Kind
    public let sessionName: String
    public let projectName: String
    /// The exit message for `.stopped`.
    public let detail: String?

    public init(sessionID: SessionID, kind: Kind, sessionName: String, projectName: String, detail: String?) {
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
    /// window of the active app) are never notified: the person is looking at them.
    public static func notifications(
        from previous: [SessionID: Session]?, to current: [SessionID: Session], projects: [Project], viewing: Set<SessionID>
    ) -> [SessionNotification] {
        guard let previous else { return [] }
        let projectNames = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var result: [SessionNotification] = []
        for (id, session) in current where !viewing.contains(id) && session.status != .archived {
            guard let before = previous[id] else { continue }
            func make(_ kind: SessionNotification.Kind, detail: String? = nil) -> SessionNotification {
                SessionNotification(
                    sessionID: id, kind: kind, sessionName: session.name, projectName: projectNames[session.projectID] ?? "", detail: detail
                )
            }
            if session.status == .waiting, before.status != .waiting {
                result.append(make(.waiting))
            } else if session.unread, !before.unread {
                result.append(make(.finished))
            } else if session.status == .stopped, before.status != .stopped {
                result.append(make(.stopped, detail: session.agents.compactMap { $0.lastExit?.message }.first))
            }
        }
        return result.sorted { ($0.sessionName, $0.sessionID.description) < ($1.sessionName, $1.sessionID.description) }
    }
}
