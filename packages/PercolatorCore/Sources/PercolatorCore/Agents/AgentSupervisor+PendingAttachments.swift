import Foundation
import PercolatorProtocol
import Synchronization

/// Pending core agent attachments (#907, ADR 0021): files staged under a client-minted agent id before `session.create`.
extension AgentSupervisor {
    /// `attachment.movePending`: a draft that switched project moves its files along.
    func movePendingAttachments(_ params: AttachmentMovePendingParams) async throws {
        guard let attachmentStore else { throw Self.attachmentsUnavailable }
        guard params.fromProjectID != params.toProjectID else { return }
        // Claimed across the check and the rename, so a create can't give the id to an agent in between.
        try await claimingPending(params.agentID) {
            try await requirePending(params.agentID)
            try await attachmentStore.movePending(
                from: attachmentStore.location(project: params.fromProjectID, agent: params.agentID),
                to: attachmentStore.location(project: params.toProjectID, agent: params.agentID)
            )
        }
    }

    /// `attachment.discardPending`: a draft dropped its files. Unknown id = nothing to do.
    func discardPendingAttachments(_ params: AttachmentDiscardPendingParams) async throws {
        guard let attachmentStore else { throw Self.attachmentsUnavailable }
        try await claimingPending(params.agentID) {
            try await requirePending(params.agentID)
            try await attachmentStore.discardPending(attachmentStore.location(project: params.projectID, agent: params.agentID))
        }
    }

    /// Runs `body` with `agent` claimed in `pendingClaims`; `invalidRequest` when something else holds it.
    private func claimingPending<T>(_ agent: AgentID, _ body: () async throws -> T) async throws -> T {
        guard pendingClaims.claim(agent) else { throw PendingAgentClaims.busy }
        defer { pendingClaims.release(agent) }
        return try await body()
    }

    /// `invalidRequest` unless `agent` is a pending id: a lower-case UUID of this host that no agent has.
    func requirePending(_ agent: AgentID) async throws {
        guard let attachmentStore else { throw Self.attachmentsUnavailable }
        try AttachmentService.checkPendingShape(agent, host: attachmentStore.host)
        if await store.session(containingAgent: agent) != nil {
            throw ProtocolError(code: .invalidRequest, message: "\(agent) is an existing agent, not a pending one")
        }
    }
}

/// The pending core agent ids being created, moved or discarded right now. Synchronous (a create releases it in a `defer`).
final class PendingAgentClaims: Sendable {
    static let busy = ProtocolError(code: .invalidRequest, message: "That pending agent id is in use by another request")
    private let ids = Mutex<Set<AgentID>>([])

    /// False when another request already holds `agent`.
    func claim(_ agent: AgentID) -> Bool { ids.withLock { $0.insert(agent).inserted } }

    func release(_ agent: AgentID) { ids.withLock { _ = $0.remove(agent) } }
}
