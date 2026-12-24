import Foundation
import PercolatorProtocol

/// A notification's Reply (#438): the person's text to an agent holding a pending request, declining that request as
/// a composer send does (#930).
extension DaemonStore {
    /// `.sent` once accepted; `.stale` when `agent` no longer holds `requestID` (answered elsewhere),
    /// the text is blank, or the daemon no longer finds it (`notFound`); `.notLoaded` before a Welcome. Other refusals throw.
    public func replyToPending(session: SessionID, agent: AgentID, requestID: String, text: String) async throws -> PendingResponse {
        guard case .connected = connection else { return .notLoaded }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              currentRequestID(session: session, agent: agent) == requestID else { return .stale }
        do {
            guard case .accepted = try await send(.agentPrompt(AgentPromptParams(agentID: agent, text: text, declining: requestID))) else {
                throw ClientError.unexpectedResponse
            }
        } catch let error as ProtocolError where error.code == .notFound {
            return .stale
        }
        return .sent
    }
}
