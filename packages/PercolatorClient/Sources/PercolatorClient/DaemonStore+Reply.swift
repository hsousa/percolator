import Foundation
import PercolatorProtocol

/// A notification's Reply (#438): the person's text to the agent holding a pending request, declining that request as
/// a composer send does (#930).
extension DaemonStore {
    /// `.sent` once accepted; `.stale` when no agent of the session holds `requestID` any more (answered elsewhere),
    /// the text is blank, or the daemon no longer finds it (`notFound`); `.notLoaded` before a Welcome. Other refusals throw.
    public func replyToPending(session: SessionID, requestID: String, text: String) async throws -> PendingResponse {
        guard case .connected = connection else { return .notLoaded }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let agent = sessionStore[session]?.agents.first(where: { $0.pendingRequest?.requestID == requestID }) else { return .stale }
        do {
            guard case .accepted = try await send(.agentPrompt(AgentPromptParams(agentID: agent.id, text: text, declining: requestID))) else {
                throw ClientError.unexpectedResponse
            }
        } catch let error as ProtocolError where error.code == .notFound {
            return .stale
        }
        return .sent
    }
}
