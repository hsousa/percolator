import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `session.messageHeld` (also the hello replay, applied before the seq guard): appended unless already held.
    func noteHeldMessage(_ message: HeldSessionMessage) {
        guard !heldMessages.contains(where: { $0.id == message.id }) else { return }
        heldMessages.append(message)
    }

    /// `session.messageHeld.resolved`: removes the message; an unknown id (answered here already) is fine.
    func noteHeldMessageResolved(_ id: String) {
        heldMessages.removeAll { $0.id == id }
        if answeringHeldMessages.contains(id) { heldResolvedWhileAnswering.insert(id) }
    }

    /// Releases (delivers) or drops a held message (person-only). The row leaves `heldMessages` at once; a failed request
    /// puts it back, except `notFound` (answered elsewhere or its sessions went away), when a `resolved` arrived meanwhile,
    /// or when the link changed.
    public func answerHeldMessage(_ id: String, release: Bool) async throws {
        try await answerPending(
            id, in: \.heldMessages, answering: \.answeringHeldMessages, resolved: \.heldResolvedWhileAnswering
        ) { try await send(.heldMessageAnswer(HeldMessageAnswerParams(messageID: id, release: release))) }
    }
}
