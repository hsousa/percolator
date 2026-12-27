import Foundation
import PercolatorProtocol

/// A message sent into the running turn that no turn read yet.
struct UnreadDelivery: Sendable {
    /// The queued prompt's id: the provider's name for the message, then its row's.
    var id: String
    /// What its row shows.
    var text: String
    var attachments: [PromptAttachment]
    /// What a provider that answers deliveries (Codex) answers it under.
    var requestID: String
    var notes: PromptNotes?
    var quickReply: String?
    /// The requests asking the provider for it back, unanswered yet.
    var recallIDs: Set<String> = []
    /// An interrupt asked for it back: its turn was cut short.
    var interrupted = false
}

/// Messages into a running turn (#1512). Each is in `unread` from its write until exactly one of: a turn read it
/// (`deliveryRead`: its row), it came back (`deliveriesReturned`: the queue has it), or the process ended (came back).
extension AgentRunner {
    /// How long the provider may take to start the turn it owes unread messages.
    static let unreadTurnGrace: Duration = .seconds(10)

    /// Writes queued prompt `id` into the running turn; false (nothing sent) when it can't go in now.
    func deliver(_ text: String, attachments: [ResolvedAttachment], notes: PromptNotes? = nil, id: String) -> Bool {
        guard canDeliver, let process else { return false }
        let requestID = "percolator-\(UUID().uuidString.lowercased())"
        let turn = TurnRequest(text: text, requestID: requestID, promptID: id, attachments: attachments)
        guard let message = connection.delivery(turn) else { return false }
        do { try process.write(message) } catch { return false }
        unread.append(UnreadDelivery(
            id: id, text: PromptSegments.displayText(text, attachments: attachments),
            attachments: PromptSegments.placed(text, attachments: attachments), requestID: requestID, notes: notes))
        return true
    }

    /// Whether message `id` is no longer the provider's (nothing will read it); false once a turn read it, or when the
    /// provider can't give it back. Asked again meanwhile (a second client, an interrupt), the first answer counts for all.
    func recall(_ id: String) async -> Bool {
        guard let process, let control = controlChannel, unread.contains(where: { $0.id == id }) else { return await isBack(id) }
        let requestID = await control.newRequestID()
        guard let index = unread.firstIndex(where: { $0.id == id }), process === self.process else { return await isBack(id) }
        guard let request = connection.recall(promptID: id, requestID: requestID) else { return false }
        unread[index].recallIDs.insert(requestID)
        do { try process.write(request) } catch { return false }
        _ = await control.await(requestID)
        return await isBack(id)
    }

    /// Whether `id` is neither unread nor read here, once the queue heard so.
    private func isBack(_ id: String) async -> Bool {
        await waitForReports()
        return !readDeliveries.contains(id) && !unread.contains { $0.id == id }
    }

    /// Asks for every unread message back ahead of an interrupt.
    func recallUnread(from process: ManagedProcess) {
        for index in unread.indices {
            unread[index].interrupted = true
            let requestID = "percolator-\(UUID().uuidString.lowercased())"
            guard unread[index].recallIDs.isEmpty, let request = connection.recall(promptID: unread[index].id, requestID: requestID) else { continue }
            unread[index].recallIDs.insert(requestID)
            try? process.write(request)
        }
    }

    /// The provider answered `requestID`: a delivery (read or refused) or a recall.
    func settleDelivery(_ requestID: String, _ result: Result<JSONValue, ProviderFailure>) {
        if let delivery = unread.first(where: { $0.requestID == requestID }) {
            switch result {
            case .success: deliveryRead(delivery.id)
            case .failure(let failure):
                if connection.lacksDeliveries(failure) { setTakesDeliveries(false) }
                returned([delivery.id], paused: false)
            }
        } else if let index = unread.firstIndex(where: { $0.recallIDs.contains(requestID) }) {
            guard case .success(let answer) = result, connection.wasRecalled(answer) else {
                // Read meanwhile (`deliveryRead` says so), or refused: still the provider's.
                unread[index].recallIDs.remove(requestID)
                return
            }
            returned([unread[index].id], paused: unread[index].interrupted)
        }
    }

    /// A turn read message `id`: its row stands where the turn is now. The first one read by the provider's own turn for
    /// unread messages is that turn's prompt.
    func deliveryRead(_ id: String) {
        guard let index = unread.firstIndex(where: { $0.id == id }) else { return }
        let delivery = unread.remove(at: index)
        readDeliveries.insert(id)
        let startsTurn = awaitsUnreadTurn
        if startsTurn {
            stopAwaitingUnreadTurn()
            setTurnPrompt(id)
        }
        conversations.publish(.userMessage(UserMessage(
            id: id, text: delivery.text, parentToolUseID: nil, sentAt: timestamp(),
            attachments: delivery.attachments.isEmpty ? nil : delivery.attachments, midTurn: startsTurn ? nil : true, quickReply: delivery.quickReply,
            notes: delivery.notes
        )), for: agent, queued: id)
        enqueue(.deliveryRead(id))
        if startsTurn { enqueue(.turnStarted) }
    }

    func deliveryReplied(_ reply: QuickReply) {
        if let index = unread.firstIndex(where: { $0.id == reply.messageID }) {
            unread[index].quickReply = reply.text
            enqueue(.deliveryReplied(reply))
        } else if readDeliveries.contains(reply.messageID) {
            conversations.publish(.quickReply(reply), for: agent)
        }
    }

    /// The turn ended with messages unread, which the provider now runs on its own: held as a turn at once (so nothing
    /// queued starts beside it), shown once it reads the first.
    func awaitUnreadTurn() {
        guard let first = unread.first else { return }
        claimUnreadTurn(first: first.id)
        awaitsUnreadTurn = true
        enqueue(.quietTurnStarted)
        armUnreadTurnGrace()
    }

    /// (Re)starts the wait for that turn; output (a background task's turn the provider had waiting) restarts it.
    func armUnreadTurnGrace() {
        unreadTurnTimer?.cancel()
        let clock = deliveryClock
        unreadTurnTimer = Task { [weak self] in
            do { try await clock.sleep(for: Self.unreadTurnGrace) } catch { return }
            await self?.unreadTurnOverdue()
        }
    }

    /// The provider never started that turn: the messages wait, paused (whether it still holds them is unknown, so they
    /// are asked back and only the person sends them again).
    private func unreadTurnOverdue() {
        guard awaitsUnreadTurn, !Task.isCancelled else { return }
        if let process { recallUnread(from: process) }
        returnUnread(paused: true)
    }

    private func stopAwaitingUnreadTurn() {
        awaitsUnreadTurn = false
        unreadTurnTimer?.cancel()
        unreadTurnTimer = nil
    }

    func returnUnread(paused: Bool) {
        guard !unread.isEmpty else { return }
        returned(unread.map(\.id), paused: paused || unread.contains(where: \.interrupted))
    }

    private func returned(_ ids: [String], paused: Bool) {
        unread.removeAll { ids.contains($0.id) }
        enqueue(.deliveriesReturned(ids, paused: paused))
        guard awaitsUnreadTurn, unread.isEmpty else { return }
        stopAwaitingUnreadTurn()
        releaseUnreadTurn()
    }

    /// The process is gone (or on its way out): what it hadn't read comes back, paused.
    func endDeliveries() {
        // The exit ends a turn it was about to start.
        stopAwaitingUnreadTurn()
        returnUnread(paused: true)
        readDeliveries = []
        setTakesDeliveries(false)
    }

    func setTakesDeliveries(_ takes: Bool) {
        guard takes != takesDeliveries else { return }
        takesDeliveries = takes
        enqueue(.deliversMidTurn(takes))
    }
}
