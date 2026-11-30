import Foundation
import PercolatorProtocol

/// Turns a daemon `HostNotification` (ids and limit metadata only) into a `SessionNotification` the app posts, with
/// names and text resolved from the store's mirror at post time. Pure.
enum NotificationEvent {
    /// nil when the mirror doesn't know the session (the event raced its `session.upserted`, or the session is gone).
    /// `stopped`: the first agent's exit message. `waiting`:
    /// the event's approval (none for a question); its tool and detail from the mirror's agent while it still holds that
    /// request, else nil.
    static func map(_ notification: HostNotification, sessions: [SessionID: Session], projects: [Project]) -> SessionNotification? {
        guard let session = sessions[notification.sessionID] else { return nil }
        let project = projects.first { $0.id == session.projectID }
        let name = session.name
        let approval = notification.approval.map { ApprovalRef(agent: $0.agent, request: $0.request) }
        let pending = notification.approval.flatMap { approval in
            session.agents.first { $0.id == approval.agent }?.pendingRequest.flatMap { $0.requestID == approval.request ? $0 : nil }
        }
        let detail: String? = switch notification.kind {
        case .stopped: session.agents.lazy.compactMap { $0.lastExit?.message }.first
        case .waiting: pending?.detail
        case .finished, .limitReached, .limitReset, .terminal, .browserApproval, .reportedDone, .reportedBlocked, .reportedFailed,
            .reportedHandoff: nil
        }
        return SessionNotification(
            sessionID: session.id, kind: Self.kind(notification.kind), sessionName: name, projectName: project?.name ?? "",
            detail: detail, resetsAt: notification.resetsAt, limitKind: notification.limitKind, approval: approval, tool: pending?.tool,
            terminalID: notification.terminalID, title: notification.title, body: notification.body)
    }

    private static func kind(_ kind: NotificationKind) -> SessionNotification.Kind {
        switch kind {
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
