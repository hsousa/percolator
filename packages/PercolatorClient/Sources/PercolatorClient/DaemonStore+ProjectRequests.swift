import Foundation
import PercolatorProtocol

/// A project an agent asked for (#1732, ADR 0078): what its card in the session's chat shows.
public struct PendingProjectRequest: Hashable, Sendable, Identifiable {
    public var sessionID: SessionID
    public var sessionName: String
    public var request: ProjectRequest

    public var id: String { request.id }

    public init(sessionID: SessionID, sessionName: String, request: ProjectRequest) {
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.request = request
    }
}

extension DaemonStore {
    /// Rebuilds `projectRequests` from the sessions; assigns only when it differs (no needless wake).
    func refreshProjectRequests() {
        var requests: [PendingProjectRequest] = []
        for session in sessionStore.values where session.status != .archived {
            for request in session.projectRequests ?? [] where request.state != .answered {
                requests.append(PendingProjectRequest(sessionID: session.id, sessionName: session.name, request: request))
            }
        }
        requests.sort { ($0.request.requestedAt, $0.id) < ($1.request.requestedAt, $1.id) }
        if requests != projectRequests { projectRequests = requests }
    }

    /// The person's answer (`session.answerProjectRequest`), with the values the card shows. Returns once the project is
    /// there, or git started cloning; throws the daemon's reason, and the request waits on. The session's upsert ends the card.
    public func answerProjectRequest(_ params: ProjectRequestAnswerParams) async throws {
        guard case .accepted = try await send(.sessionAnswerProjectRequest(params)) else { throw ClientError.unexpectedResponse }
    }
}
