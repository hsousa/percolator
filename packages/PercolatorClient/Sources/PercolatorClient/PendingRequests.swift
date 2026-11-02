import Foundation
import PercolatorProtocol

extension Session {
    /// The session's current pending request: the first agent (in agent order) holding one, whatever its kind. The ONE
    /// rule the sidebar row, the waiting notification (`NotificationPolicy`) and `DaemonStore.respondToPending` share,
    /// so a notification's Allow / Deny never answers a request the row doesn't show.
    public var firstPendingRequest: (agent: AgentID, request: PendingRequestSummary)? {
        for agent in agents {
            if let request = agent.pendingRequest { return (agent.id, request) }
        }
        return nil
    }
}

/// What `DaemonStore.respondToPending` did.
public enum PendingResponse: Equatable, Sendable {
    /// The answer was sent and accepted.
    case sent
    /// Nothing to answer: the request is no longer the session's current one, or it was answered elsewhere (`notFound`).
    case stale
    /// The store has no snapshot to judge by (not connected yet, or reconnecting): nothing was sent.
    case notLoaded
}
