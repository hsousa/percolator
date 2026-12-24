import Foundation
import os
import PercolatorProtocol

private let messageLogger = Logger(subsystem: "dev.percolator.daemon", category: "session-messages")

/// Session messages (#701, ADR 0012): `session.list` shows every live session on the host as metadata; `session.send` hands
/// text to another live session on the same host, delivered as a turn on its agent (`TurnKind.sessionMessage`: an
/// info-notice row naming the sender; the prompt frames it as work the person delegated through that session, ADR 0043,
/// never as the person's own message). Messages wait in memory per
/// recipient (lost with the daemon), batched while it runs and delivered once a turn settles successfully, like child events.
/// The hop guard holds a message for the person (`session.messageHeld`) when its chain is too deep or its sender too chatty.
extension SessionManager {
    static let maxPendingMessages = 64
    static let maxHeldMessages = 32

    // MARK: List

    /// `session.list` for `caller`: every live session on the host (not archived, missing or still being created), newest
    /// activity first, each with its open agents (#1454; `agent` = the calling one). Metadata only; the caller's own children
    /// also carry their git summary.
    public func listSessions(for caller: SessionID, agent: AgentID? = nil) async throws -> SessionDigests {
        guard await store.session(caller) != nil else { throw ProtocolError(code: .notFound, message: "No such session \(caller)") }
        var names: [ProjectID: String] = [:]
        var digests: [SessionDigest] = []
        let snapshot = await store.snapshot
        let live = snapshot.sessions.filter { $0.status != .archived && $0.status != .missing && $0.status != .creating }
        for session in live.sorted(by: { ($0.lastActivityAt, $0.id.local) > ($1.lastActivityAt, $1.id.local) }) {
            if names[session.projectID] == nil { names[session.projectID] = await store.project(session.projectID)?.name ?? "" }
            let own = session.parentID == caller
            digests.append(SessionDigest(
                id: session.id, name: session.name, projectID: session.projectID, projectName: names[session.projectID] ?? "",
                status: session.status, outcome: session.outcome, isChild: own ? true : nil, git: own ? session.git : nil,
                model: session.defaultAgent?.settings?.model, effort: session.defaultAgent?.settings?.effort,
                agents: session.agents.map { Self.digest(of: $0, in: session, for: agent) }
            ))
        }
        // Every project added on the host, so an agent can name one for a child (#1132), even with no live session.
        let projects = snapshot.projects.map { ProjectDigest(id: $0.id, name: $0.name) }
        return SessionDigests(sessions: digests, projects: projects)
    }

    private static func digest(of agent: Agent, in session: Session, for caller: AgentID?) -> AgentDigest {
        AgentDigest(
            id: agent.id, name: session.name(of: agent.id), provider: agent.resolvedProvider, turn: agent.turn, outcome: agent.outcome,
            isCaller: caller != nil && agent.id == caller ? true : nil, isAddedByCaller: caller != nil && agent.addedBy == caller ? true : nil)
    }

    // MARK: Send

    /// `session.send`: `sessionID` (the calling session) messages `to`: another session, or itself with
    /// `toAgent` naming another of its agents (#1454). `invalidRequest` for another host, the calling agent, an archived
    /// or agentless recipient, or text that is blank or over `SessionSendParams.maxTextBytes`; `notFound` for an unknown
    /// session or a `toAgent` it doesn't have (else its default agent takes it). `agentID` = the calling tool's agent, whose
    /// turn's hops the message continues (nil: the session's only one). A parent's message to its own child is an instruction. Past the hop or rate limit it is held for the person.
    public func sendSessionMessage(_ params: SessionSendParams, agent agentID: AgentID? = nil) async throws -> SessionSent {
        let text = params.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= SessionSendParams.maxTextBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A message needs text of at most \(SessionSendParams.maxTextBytes) bytes")
        }
        guard params.to.host == hostID else {
            throw ProtocolError(code: .invalidRequest, message: "A session can only message sessions on its own host")
        }
        guard let sender = await store.session(params.sessionID), sender.status != .archived else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard let recipient = await store.session(params.to) else { throw ProtocolError(code: .notFound, message: "No such session \(params.to)") }
        guard recipient.status != .archived, recipient.status != .missing, recipient.status != .creating,
              !recipient.agents.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "Session \(PersonOnly.quoted(recipient.name, or: "that session")) can't take a message now")
        }
        if let named = params.toAgent, !recipient.agents.contains(where: { $0.id == named }) {
            throw ProtocolError(code: .notFound, message: "Session \(PersonOnly.quoted(recipient.name, or: "that session")) has no open agent \(named)")
        }
        let from = (agentID ?? sender.soleAgent?.id).flatMap { id in sender.agents.first { $0.id == id } }
        let inside = recipient.id == sender.id
        if inside {
            guard let named = params.toAgent else {
                throw ProtocolError(code: .invalidRequest, message: "Name the agent of your session the message is for (session_list shows them)")
            }
            guard let from, named != from.id else { throw ProtocolError(code: .invalidRequest, message: "An agent can't message itself") }
        }
        let hops = from.flatMap { messageHops[$0.id] }
        let namesSender = inside || sender.agents.count > 1
        let message = SessionMessage(
            from: sender.id, fromName: sender.name, fromProject: await store.project(sender.projectID)?.name ?? "", to: recipient.id, text: text,
            hops: (hops ?? -1) + 1, fromParent: recipient.parentID == sender.id, toAgent: params.toAgent,
            fromAgent: namesSender ? from?.id : nil, fromAgentName: namesSender ? await optionalAgentName(from) : nil,
            fromAdder: inside && recipient.agents.contains { $0.id == params.toAgent && $0.addedBy == from?.id }
        )
        if let hold = messageGuard.admit(sender: sender.id, hops: message.hops, at: messageElapsed()) {
            guard heldMessages.count < Self.maxHeldMessages else {
                throw ProtocolError(code: .sessionBusy, message: "\(hold.reason) Too many messages already wait for the person.")
            }
            await holdMessage(message, recipient: recipient, reason: hold.reason)
            return SessionSent(status: .held, reason: hold.reason)
        }
        await enqueueMessage(message)
        return SessionSent(status: sessionMessages[recipient.id]?.contains(where: { $0.id == message.id }) == true ? .queued : .delivered)
    }

    private func enqueueMessage(_ message: SessionMessage) async {
        var pending = sessionMessages[message.to, default: []]
        if pending.count >= Self.maxPendingMessages { pending.removeFirst(pending.count - Self.maxPendingMessages + 1) }
        pending.append(message)
        sessionMessages[message.to] = pending
        await deliverSessionMessages(to: message.to)
    }

    /// How many messages wait for `session`'s next turn.
    func pendingSessionMessageCount(for session: SessionID) -> Int { sessionMessages[session]?.count ?? 0 }

    // MARK: Held

    private func holdMessage(_ message: SessionMessage, recipient: Session, reason: String) async {
        heldMessages[message.id] = message
        heldReasons[message.id] = reason
        heldOrder.append(message.id)
        let held = await heldCard(message, recipient: recipient, reason: reason)
        // Its recipient's agent may have closed while its name was read.
        guard heldMessages[message.id] != nil else { return }
        publishMessageEvent(.heldMessageHeld(held))
    }

    /// What the person sees of a held message: agents named alone inside one session, beside their session's name elsewhere.
    private func heldCard(_ message: SessionMessage, recipient: Session, reason: String) async -> HeldSessionMessage {
        let excerpt = message.text.count > HeldSessionMessage.maxExcerptLength
            ? String(message.text.prefix(HeldSessionMessage.maxExcerptLength - 1)) + "…" : message.text
        let toAgent = recipient.agents.count > 1 ? await optionalAgentName(recipient.agents.first { $0.id == message.toAgent }) : nil
        func name(_ session: String, _ agent: String?) -> String {
            guard let agent else { return session }
            return message.isInside ? agent : "\(session) · \(agent)"
        }
        return HeldSessionMessage(
            id: message.id, from: message.from, fromName: name(message.fromName, message.fromAgentName), to: message.to,
            toName: name(recipient.name, toAgent), excerpt: excerpt, reason: reason)
    }

    private func optionalAgentName(_ agent: Agent?) async -> String? {
        guard let agent else { return nil }
        return await agentName(agent)
    }

    /// `session.heldMessage.answer` (person-only): release delivers the held message, else it is dropped. `notFound` when no
    /// held message has the id (answered, or its sender or recipient went away).
    public func answerHeldMessage(_ params: HeldMessageAnswerParams) async throws {
        guard let message = heldMessages[params.messageID] else { throw ProtocolError(code: .notFound, message: "No such held message") }
        removeHeld(message.id)
        guard params.release else { return }
        // The sender or recipient may have been archived while it waited: then it goes nowhere.
        guard let recipient = await store.session(message.to), recipient.status != .archived, recipient.status != .missing else {
            throw ProtocolError(code: .notFound, message: "The session this message was for is gone")
        }
        guard !message.isInside || recipient.agents.contains(where: { $0.id == message.toAgent }) else {
            throw ProtocolError(code: .notFound, message: "The agent this message was for is gone")
        }
        await enqueueMessage(message)
    }

    /// Held messages in arrival order, replayed to a client that says hello later.
    public func pendingHeldMessages() async -> [HeldSessionMessage] {
        var held: [HeldSessionMessage] = []
        for id in heldOrder {
            guard let message = heldMessages[id], let recipient = await store.session(message.to) else { continue }
            held.append(await heldCard(message, recipient: recipient, reason: heldReasons[id] ?? ""))
        }
        return held
    }

    private func removeHeld(_ id: String) {
        guard heldMessages.removeValue(forKey: id) != nil else { return }
        heldReasons.removeValue(forKey: id)
        heldOrder.removeAll { $0 == id }
        publishMessageEvent(.heldMessageResolved(id))
    }

    private func publishMessageEvent(_ event: Event) {
        let store = store
        let previous = messageEventTail
        messageEventTail = Task {
            await previous?.value
            await store.publishNotice(event)
        }
    }

    /// A session was archived: what waits for it, from it or for it to be released goes with it.
    func dropMessages(of archived: Session) {
        let session = archived.id
        sessionMessages.removeValue(forKey: session)
        for agent in archived.ownedAgents { messageHops.removeValue(forKey: agent.id) }
        messageGuard.forget(session)
        for (id, message) in heldMessages where message.from == session || message.to == session { removeHeld(id) }
    }

    // MARK: Delivery

    /// Starts a turn on each agent of `recipient` that messages wait for (`only`: just that one), with all of its messages,
    /// under the rules of `deliverChildEvents`.
    func deliverSessionMessages(to recipient: SessionID, only: AgentID? = nil) async {
        guard let waiting = sessionMessages[recipient], !waiting.isEmpty, let session = await store.session(recipient) else { return }
        for agent in session.recipients(for: waiting.map(\.toAgent)) where only == nil || agent == only {
            await deliverSessionMessages(to: recipient, agent: agent)
        }
    }

    private func deliverSessionMessages(to recipient: SessionID, agent: AgentID) async {
        await startWaitingTurn(on: agent, in: recipient) { current, live, project in
            var messages = (sessionMessages[recipient] ?? []).filter { current.recipient(for: $0.toAgent) == agent }
            let others = (sessionMessages[recipient] ?? []).filter { current.recipient(for: $0.toAgent) != agent }
            sessionMessages[recipient] = others.isEmpty ? nil : others
            // One between two agents of this session whose recipient closed is for nobody else, least of all its sender.
            messages.removeAll { $0.isInside && $0.toAgent != agent }
            guard !messages.isEmpty, let prompt = await agents.continuationPrompt(SessionMessage.body(for: messages, toAdded: live.addedBy != nil), for: live) else { return }
            // The turn's own sends are one hop deeper than the deepest message that started it.
            messageHops[agent] = messages.map(\.hops).max() ?? 0
            do {
                try await agents.startTurn(prompt, agent: agent, in: current, project: project, kind: .sessionMessage(notice: SessionMessage.notice(for: messages)))
            } catch {
                messageLogger.error("Couldn't deliver messages to \(recipient.local, privacy: .public): \(String(describing: error), privacy: .public)")
                messageHops.removeValue(forKey: agent)
                // Kept for the next try (a message or a settle), ahead of anything that arrived meanwhile.
                sessionMessages[recipient] = messages + (sessionMessages[recipient] ?? [])
            }
        }
    }

    /// Every recipient with messages waiting (a drain that ended, a cancelled one).
    func deliverAllSessionMessages() async {
        for recipient in Array(sessionMessages.keys) { await deliverSessionMessages(to: recipient) }
    }

    /// The hops of the message-triggered turn `agent` runs now; nil = its turn isn't a message's.
    func messageTurnHops(of agent: AgentID) -> Int? { messageHops[agent] }

    /// Test seam: makes `agent`'s turn a message-triggered one of `hops` hops (nil: not one).
    func setMessageTurnHops(_ hops: Int?, for agent: AgentID) { messageHops[agent] = hops }

    /// A turn of `agent` ended, however it ended: sends from its next turn are a chain's start again unless a message starts it.
    func noteMessageTurnEnded(_ agent: AgentID) { messageHops.removeValue(forKey: agent) }
}
