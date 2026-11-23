import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `session.spawnApproval` (also the hello replay, applied before the seq guard): appended unless already pending.
    func noteSpawnApproval(_ request: SpawnApprovalRequest) {
        guard !pendingSpawnApprovals.contains(where: { $0.id == request.id }) else { return }
        pendingSpawnApprovals.append(request)
    }

    /// `session.spawnApproval.resolved`: removes the request; an unknown id (answered here already) is fine.
    func noteSpawnApprovalResolved(_ id: String) {
        pendingSpawnApprovals.removeAll { $0.id == id }
        if answeringSpawnApprovals.contains(id) { spawnResolvedWhileAnswering.insert(id) }
    }

    /// Answers a pending spawn approval (person-only): Allow once, Allow up to N / M at a time, or Deny. The row leaves
    /// `pendingSpawnApprovals` at once; a failed request puts it back, except `notFound` (answered elsewhere, expired or the
    /// asker left), when a `resolved` arrived meanwhile, or when the link changed.
    public func answerSpawnApproval(_ id: String, _ answer: SpawnApprovalAnswer) async throws {
        try await answerPending(
            id, in: \.pendingSpawnApprovals, answering: \.answeringSpawnApprovals, resolved: \.spawnResolvedWhileAnswering
        ) { try await send(.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: id, answer: answer))) }
    }

    /// Clears the session's spawn budget (`session.revokeSpawnBudget`): its next spawn asks the person again.
    public func revokeSpawnBudget(sessionID: SessionID) async throws {
        _ = try await send(.sessionRevokeSpawnBudget(SessionTarget(sessionID: sessionID)))
    }

    /// Detaches `confirmation.child` from its parent (`session.detach`, person-only), then puts it where the person
    /// dropped it (`confirmation.placement`, sidebar ops). A failed detach sends nothing more; a failed placement
    /// leaves the child detached where it was (the error is thrown, the detach stands).
    public func detachSession(_ confirmation: DetachConfirmation) async throws {
        _ = try await send(.sessionDetach(SessionTarget(sessionID: confirmation.child)))
        if !confirmation.placement.isEmpty { try await applySidebar(confirmation.placement) }
    }
}
