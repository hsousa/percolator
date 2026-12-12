import Foundation
import PercolatorProtocol

/// Run Setup Again (#1374, ADR 0047): the project's `worktrees.setup` once more in a worktree session.
extension DaemonStore {
    /// Whether Run Setup Again applies to `session`: a live worktree session on a daemon that knows `session.runSetup`.
    /// Whether the project configures any setup is the daemon's to say (it refuses with a message).
    public func canRunSetup(_ session: Session) -> Bool {
        guard session.status != .archived, session.status != .creating, case .worktree = session.workspace else { return false }
        return supports(method: "session.runSetup")
    }

    /// `session.runSetup`: a new Setup terminal (revealed); the session's change arrives with its upsert.
    public func runSetup(_ id: SessionID) async throws {
        guard case .session = try await send(.sessionRunSetup(SessionTarget(sessionID: id))) else { throw ClientError.unexpectedResponse }
    }
}
