import Foundation
import PercolatorProtocol

/// Session topics (`sub`/`unsub session:<id>`, #156): a remote daemon admits a session's agent, terminal, diff and files
/// streams only on a connection that joined the session's topic. Every per-session model built over this store holds the
/// topic while it runs (`SessionTopic`, `TopicHold`, #226), so nothing joins by hand.
extension DaemonStore: SessionTopics {
    /// Takes one hold on `session`'s topic. Reference-counted: the first hold sends `sub`, the last `unfollowSession`
    /// sends `unsub`; held across reconnects (re-sent before the new link is exposed). Returns once the `sub` this hold
    /// depends on was answered, so the caller's subscribe always follows it; a `sub` that fails, or has no connection,
    /// is not an error (the next connect sends it; a refused stream answers `notSubscribed`, which `rejoinSession` fixes).
    public func followSession(_ session: SessionID) async {
        let count = topicHolds[session, default: 0] + 1
        topicHolds[session] = count
        if count == 1 { enqueueTopic(.sub(.session(session)), for: session) }
        await settleTopic(session)
    }

    public func unfollowSession(_ session: SessionID) async {
        guard let count = topicHolds[session] else { return }
        guard count == 1 else {
            topicHolds[session] = count - 1
            return
        }
        topicHolds[session] = nil
        enqueueTopic(.unsub(.session(session)), for: session)
        await settleTopic(session)
    }

    /// Sends `sub` again for a held topic (the daemon refused a stream with `notSubscribed`); no-op when not held.
    public func rejoinSession(_ session: SessionID) async {
        guard topicHolds[session] != nil else { return }
        enqueueTopic(.sub(.session(session)), for: session)
        await settleTopic(session)
    }

    /// The session holding `agent`, from the mirror (nil until a Welcome or event lists it). A wrong mapping (mirror and
    /// daemon disagree) makes the model re-join the wrong topic and retry at max backoff for as long as it runs: bounded,
    /// and unlikely (an agent never moves between sessions).
    public func sessionID(forAgent agent: AgentID) -> SessionID? {
        sessionsByID.values.first { $0.agents.contains { $0.id == agent } }?.id
    }

    /// The session holding `terminal`, from the mirror (nil until a Welcome or event lists it).
    public func sessionID(forTerminal terminal: TerminalID) -> SessionID? {
        sessionsByID.values.first { $0.terminals.contains { $0.id == terminal } }?.id
    }

    /// Chains `request` behind the session's earlier topic requests, so a `sub` and the `unsub` that follows it reach
    /// the daemon in order whatever their callers' interleaving. Sent on the link current when its turn comes; none
    /// (disconnected, or the reconnect's resend hasn't exposed the new link yet) sends nothing: `resendTopics` brings
    /// the daemon in line with `topicHolds`.
    private func enqueueTopic(_ request: Request, for session: SessionID) {
        guard joinsTopics else { return }
        let previous = topicTails[session]
        topicTails[session] = Task { [weak self] in
            await previous?.value
            guard let link = self?.link else { return }
            do {
                if case .failure(let error) = try await link.request(request) {
                    Self.logger.debug("\(request.method) \(session) refused: \(error)")
                }
            } catch {
                Self.logger.debug("\(request.method) \(session) failed: \(error)")
            }
        }
    }

    /// Waits for every topic request queued for `session` so far; drops the chain once it is done and nothing newer
    /// was queued behind it.
    private func settleTopic(_ session: SessionID) async {
        guard let tail = topicTails[session] else { return }
        await tail.value
        if topicTails[session] == tail { topicTails[session] = nil }
    }

    /// Brings the daemon's topics for `link` in line with `topicHolds`, before the link is exposed. The sends suspend, and
    /// a follow or unfollow arriving meanwhile finds no link to send on, so it repeats until nothing changed during a pass.
    func resendTopics(on link: any DaemonLink) async throws {
        guard joinsTopics else { return }
        var sent: Set<SessionID> = []
        while true {
            let wanted = Set(topicHolds.keys)
            let toSend = wanted.subtracting(sent)
            let toDrop = sent.subtracting(wanted)
            if toSend.isEmpty, toDrop.isEmpty { return }
            for session in toSend {
                sent.insert(session)
                if case .failure(let error) = try await link.request(.sub(.session(session))) { throw error }
            }
            for session in toDrop {
                sent.remove(session)
                _ = try? await link.request(.unsub(.session(session)))
            }
        }
    }
}
