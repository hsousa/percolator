import Foundation
import os
import PercolatorProtocol

private let deliveryLogger = Logger(subsystem: "dev.percolator.daemon", category: "prompt-queue")

/// Queued prompts sent into the running turn (#1512). One stays in the queue, marked `delivered`, until a turn reads it (its
/// row and its removal are one transaction, `ConversationHub.publish(queued:)`) or the runner gives it back unmarked.
extension AgentSupervisor {
    func hasPendingRequest(_ agentID: AgentID) async -> Bool { await existingRunner(agentID)?.hasPendingRequest ?? false }

    static func alreadyRead() -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "The agent already read this message")
    }

    /// Whether `item` may go into a running turn at all: a person's message that isn't a slash command (Claude runs one
    /// only as a turn of its own).
    static func isDeliverable(_ item: QueuedPrompt) -> Bool {
        item.origin == nil && PromptDelivery.takes(item.text)
    }

    /// Sends queued prompt `id` into the agent's running turn; false, with the prompt queued as it was, when that can't be
    /// done now. Delivered prompts stand ahead of the ones that wait, in the order sent.
    func deliverQueued(_ id: String, agent agentID: AgentID, in session: Session) async -> Bool {
        guard let runner = existingRunner(agentID), let agent = session.agents.first(where: { $0.id == agentID }), let provider = provider(for: agent),
              let item = queue(of: agentID, in: session).items.first(where: { $0.id == id }), !item.isDelivered, Self.isDeliverable(item),
              await runner.canDeliver else { return false }
        let resolved: [ResolvedAttachment]
        do {
            let (found, location) = try await resolveAttachments(item.attachments ?? [], agent: agentID, in: session)
            resolved = await prepareTurnAttachments(found, provider: provider, location: location, agent: agentID)
            if let location { await recordSent(resolved, in: location, agent: agentID) }
        } catch {
            // Its dispatch, once the turn ends, says so to the person (`noteMissingAttachments`).
            deliveryLogger.error("Couldn't resolve the attachments of a message for \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
        // Marked (and stored) before the write: a crash right after it must not find the prompt unmarked and running.
        var marked = false
        var ahead: Set<String> = []
        mutateQueue(agentID, in: session) { queue in
            guard let index = queue.items.firstIndex(where: { $0.id == id }) else { return }
            ahead = Set(queue.items[..<index].map(\.id))
            var item = queue.items.remove(at: index)
            item.delivered = true
            queue.items.insert(item, at: queue.items.firstIndex { !$0.isDelivered } ?? queue.items.endIndex)
            marked = true
        }
        guard marked else { return false }
        if await runner.deliver(item.text, attachments: resolved, notes: item.notes, id: id) { return true }
        // Back behind what was sent before it.
        mutateQueue(agentID, in: session) { queue in
            guard let index = queue.items.firstIndex(where: { $0.id == id }) else { return }
            let item = queue.items.remove(at: index).undelivered
            queue.items.insert(item, at: queue.items.lastIndex { ahead.contains($0.id) }.map { $0 + 1 } ?? 0)
        }
        return false
    }

    /// Takes delivered prompt `id` back from the provider, so the queue may drop it: throws once a turn read it.
    func recallDelivered(_ id: String, agent agentID: AgentID, in session: Session) async throws {
        guard let item = queue(of: agentID, in: session).items.first(where: { $0.id == id }), item.isDelivered,
              let runner = existingRunner(agentID) else { return }
        guard await runner.recall(id) else { throw Self.alreadyRead() }
    }

    /// Applies what the runner says about delivered prompts; false for any other update.
    func recordDelivery(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async -> Bool {
        switch update {
        case .deliveryRead, .deliveryReplied, .deliveriesReturned: break
        default: return false
        }
        guard let session = await store.session(sessionID), session.status != .archived else { return true }
        switch update {
        case .deliveryRead(let id):
            noteSteered(agentID)
            // The stored queue loses it with its row's write; this is the memory's turn, and what it stores must not come first.
            await conversations.sync()
            _ = try? removeQueued(id, agent: agentID, in: session)
        case .deliveryReplied(let reply):
            mutateQueue(agentID, in: session) { queue in
                guard let index = queue.items.firstIndex(where: { $0.id == reply.messageID && $0.isDelivered }) else { return }
                queue.items[index].quickReply = reply.text
            }
        case let .deliveriesReturned(ids, paused):
            unmarkDelivered(ids, agent: agentID, in: session)
            if paused, ids.contains(where: { hasQueued($0, agent: agentID, in: session) }) { setQueuePaused(true, agent: agentID, in: session) }
        default: break
        }
        return true
    }

    private func unmarkDelivered(_ ids: [String], agent agentID: AgentID, in session: Session) {
        mutateQueue(agentID, in: session) { queue in
            for index in queue.items.indices where ids.contains(queue.items[index].id) {
                queue.items[index] = queue.items[index].undelivered
            }
        }
    }
}

extension QueuedPrompt {
    /// The prompt waiting for a turn of its own: no mark, and no reply (it spoke of the turn that never read it).
    var undelivered: QueuedPrompt {
        var item = self
        item.delivered = nil
        item.quickReply = nil
        return item
    }
}
