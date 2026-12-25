import Foundation
import PercolatorProtocol

/// Turns a daemon `HostNotification` (ids and limit metadata only) into a `SessionNotification` the app posts, with
/// names and text resolved from the store's mirror at post time. Pure.
enum NotificationEvent {
    /// nil when the mirror doesn't know the session (the event raced its `session.upserted`, or the session is gone).
    /// `stopped`: its agent's exit message. `waiting`:
    /// the event's approval (none for a question); its tool and detail from the mirror's agent while it still holds that
    /// request, else nil.
    static func map(_ notification: HostNotification, sessions: [SessionID: Session], projects: [Project]) -> SessionNotification? {
        guard let session = sessions[notification.sessionID], let kind = Self.kind(notification.kind) else { return nil }
        let project = projects.first { $0.id == session.projectID }
        // The host's rule for names, tool and detail (`NotificationText.Facts`), shared with its phone pushes.
        let facts = NotificationText.Facts(notification, session: session, projectName: project?.name ?? "", hostName: nil)
        let approval = notification.approval.map { ApprovalRef(agent: $0.agent, request: $0.request) }
        // A wait on a question (#438): the request a Reply declines (its wording is `facts.detail`).
        let question = notification.kind == .waiting && approval == nil
            ? session.pendingRequest(of: notification.agentID).flatMap { $0.request.kind == .question ? ApprovalRef(agent: $0.agent, request: $0.request.requestID) : nil }
            : nil
        return SessionNotification(
            sessionID: session.id, kind: kind, sessionName: facts.sessionName, projectName: facts.projectName,
            detail: facts.detail, resetsAt: notification.resetsAt, limitKind: notification.limitKind, approval: approval, tool: facts.tool,
            terminalID: notification.terminalID, title: notification.title, body: notification.body, question: question,
            agentID: notification.agentID, agentName: facts.agentName)
    }

    /// nil for `test`: only phone pushes carry it (#1131).
    private static func kind(_ kind: NotificationKind) -> SessionNotification.Kind? {
        switch kind {
        case .waiting: .waiting
        case .finished: .finished
        case .stopped: .stopped
        case .limitReached: .limitReached
        case .limitReset: .limitReset
        case .terminal: .terminal
        case .browserApproval: nil
        case .reportedDone: .reportedDone
        case .reportedBlocked: .reportedBlocked
        case .reportedFailed: .reportedFailed
        case .reportedHandoff: .reportedHandoff
        case .mergeQueueConsent: .mergeQueueConsent
        case .mergeQueuePaused: .mergeQueuePaused
        case .mergeQueueReturned: .mergeQueueReturned
        case .test: nil
        }
    }
}
