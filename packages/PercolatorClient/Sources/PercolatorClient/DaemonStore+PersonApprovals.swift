import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `person.approval` (also the hello replay, which carries the Welcome's seq and so is applied before the seq guard):
    /// appended unless that request id is already pending.
    func notePersonApproval(_ request: PersonApprovalRequest) {
        guard !pendingPersonApprovals.contains(where: { $0.id == request.id }) else { return }
        pendingPersonApprovals.append(request)
    }

    /// `person.approval.resolved`: removes the request; an unknown id (answered here already) is fine.
    func notePersonApprovalResolved(_ id: String) {
        pendingPersonApprovals.removeAll { $0.id == id }
        if answeringPersonApprovals.contains(id) { personResolvedWhileAnswering.insert(id) }
    }

    /// Answers a pending person approval (`person.approval.answer`, ADR 0005): Allow once (`allow`) or Deny. The row
    /// leaves `pendingPersonApprovals` at once; a failed request puts it back where it was, except `notFound` (answered
    /// first elsewhere, expired, or the asker left), when a `resolved` arrived meanwhile, or when the link changed.
    public func answerPersonApproval(_ id: String, allow: Bool) async throws {
        try await answerPending(
            id, in: \.pendingPersonApprovals, answering: \.answeringPersonApprovals, resolved: \.personResolvedWhileAnswering
        ) { try await send(.personApprovalAnswer(PersonApprovalAnswerParams(id: id, allow: allow))) }
    }
}
