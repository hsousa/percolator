import Foundation
import PercolatorProtocol

/// What `DaemonStore.respondToPending` did.
public enum PendingResponse: Equatable, Sendable {
    /// The answer was sent and accepted.
    case sent
    /// Nothing to answer: the request is no longer the session's current one, or it was answered elsewhere (`notFound`).
    case stale
    /// The store has no snapshot to judge by (not connected yet, or reconnecting): nothing was sent.
    case notLoaded
}
