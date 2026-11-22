import Foundation
import PercolatorProtocol

/// `session.create` with a client-minted core agent id and the attachments uploaded under it (#907, ADR 0021).
extension SessionManager {
    /// `invalidRequest` for more than `maxPerPrompt` attachments, a number below 1 or repeated.
    static func validateAttachmentList(_ attachments: [PromptAttachment]) throws {
        guard attachments.count <= AttachmentLimits.maxPerPrompt else {
            throw ProtocolError(code: .invalidRequest, message: "At most \(AttachmentLimits.maxPerPrompt) attachments per message")
        }
        guard attachments.allSatisfy({ $0.number >= 1 }), Set(attachments.map(\.number)).count == attachments.count else {
            throw ProtocolError(code: .invalidRequest, message: "Attachment numbers must be unique and positive")
        }
    }

    /// Claims `params.agentID` for the length of the create (`PendingAgentClaims`: a second create, a move or a discard of the
    /// same id is refused meanwhile); nil without one. The caller releases it.
    func claimPendingAgent(_ params: SessionCreateParams) throws -> AgentID? {
        guard let id = params.agentID else { return nil }
        guard agents.pendingClaims.claim(id) else { throw PendingAgentClaims.busy }
        return id
    }

    /// The create's attachments, checked like `agent.prompt`'s (list rules, then every id in the pending agent's store:
    /// `attachmentNotFound`), with `info` filled; empty without any. `agentID` must be a pending id (UUID of this host that
    /// no agent has: `invalidRequest`), and attachments need one. Nothing is changed, so a refused create keeps its files.
    func checkPendingCreate(_ params: SessionCreateParams, in project: ProjectID) async throws -> [PromptAttachment] {
        let attachments = params.attachments ?? []
        try Self.validateAttachmentList(attachments)
        guard let agentID = params.agentID else {
            guard attachments.isEmpty else {
                throw ProtocolError(code: .invalidRequest, message: "Attachments need the agent id they were uploaded under")
            }
            return []
        }
        try await agents.requirePending(agentID)
        return try await agents.checkAttachments(attachments, agent: agentID, project: project)
    }
}
