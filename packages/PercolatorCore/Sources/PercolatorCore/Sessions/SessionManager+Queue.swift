import Foundation
import os
import PercolatorProtocol

private let queueLogger = Logger(subsystem: "dev.percolator.daemon", category: "prompt-queue")

/// The prompt queue's dispatcher (#148): a prompt sent while the agent works (or while others wait) is queued, and each turn
/// that ends successfully starts the next one. A turn that ends any other way pauses the queue; a new prompt or Send now
/// resumes it. Everything that may start a turn holds the session's operation guard, so a dispatch never collides with an
/// archive, a clear or another prompt, and re-reads the session under it.
extension SessionManager {
    /// Makes the supervisor tell this manager of every settled turn. Call once, before any prompt.
    func installQueueHooks() async {
        await agents.setTurnSettledHandler { [weak self] agentID, sessionID, succeeded, housekeeping, turn in
            await self?.turnSettled(agentID, session: sessionID, succeeded: succeeded, housekeeping: housekeeping, turn: turn)
        }
        await agents.setTurnStartedHandler { [weak self] agentID, sessionID in
            await self?.takeLandingBaseline(agentID, session: sessionID)
        }
        await installChildEventHooks()
        await agents.setLimitResetHandler { [weak self] agentID, sessionID in
            await self?.limitReset(agentID, session: sessionID)
        }
        await agents.idleCompactor.setHandler { [weak self] agentID in
            await self?.idleCompact(agentID)
        }
    }

    /// Work the merge queue returned meanwhile says what to do next, so it goes before a bare "continue".
    private func limitReset(_ agentID: AgentID, session sessionID: SessionID) async {
        if let project = await store.session(sessionID)?.projectID { await mergeQueue?.deliver(project) }
        await resumeAfterLimit(agentID, session: sessionID)
    }

    func setAfterTurnCheckForTesting(_ hook: (@Sendable () async -> Void)?) { afterTurnCheck = hook }
    func setDuringClaimForTesting(_ hook: (@Sendable () async -> Void)?) { duringClaim = hook }

    /// `prompt`'s claim on the session's guard: `sessionBusy` while another operation holds it, except while queue work holds
    /// it or the agent has prompts queued. This prompt would then queue anyway, so it waits for the guard instead.
    /// The holder may let go while this suspends (#1177: an idle compaction's launch ending during the queue read), so the
    /// guard is looked at again, with nothing in between, before refusing.
    func claimForPrompt(_ agentID: AgentID, in session: Session) async throws {
        let id = session.id
        while isOperationHeld(id) {
            await duringClaim?()
            // Another agent's prompt is starting (ADR 0056): agents of a session never refuse each other's.
            if let other = promptingAgents[id], other != agentID { return await waitForOperation(on: id) }
            if queueOperations.contains(id) { return await waitForOperation(on: id) }
            if await !agents.queue(of: agentID, in: session).isEmpty { return await waitForOperation(on: id) }
            if isOperationHeld(id), !queueOperations.contains(id) { throw await busyError(id) }
        }
        await waitForOperation(on: id)  // free: claims it without waiting
    }

    /// `prompt`'s last step, under the guard with the session re-read: while a turn runs, or while prompts are queued, the
    /// text joins the queue (resuming it if it was paused, and starting its head now when no turn runs); otherwise it starts
    /// the turn. A head that can't start fails this prompt with the start's error: the head goes back (the queue paused) and
    /// this text leaves the queue again, so the composer that keeps it never sends it twice. `declining` (#930): see
    /// `declineAndSendNext`. `delivery` `.now` (#1512): into the running turn, past what waits, when the agent takes it.
    func deliver(
        _ text: String, attachments: [PromptAttachment] = [], declining: String? = nil, delivery: PromptDelivery? = nil,
        origin: PromptOrigin? = nil, next: String? = nil, notes: PromptNotes? = nil,
        agent agentID: AgentID, in session: Session, project: Project
    ) async throws {
        let queue = await agents.queue(of: agentID, in: session)
        let inTurn = await agents.isInTurn(agentID)
        if draining {
            // Held for after the restart (or a cancelled drain): queued, the queue running, nothing started.
            let queuedID = try await agents.enqueuePrompt(text, attachments: attachments, origin: origin, next: next, notes: notes, agent: agentID, in: session)
            if queue.paused { await agents.setQueuePaused(false, agent: agentID, in: session) }
            if let declining { await declineAndSendNext(declining, sending: queuedID, agent: agentID, in: session) }
            return
        }
        guard inTurn || !queue.isEmpty else {
            // A request can wait with no turn running (a background task's): denied before the message starts one.
            if let declining { _ = await agents.decline(declining, of: agentID) }
            try await agents.startTurn(
                text, attachments: attachments, agent: agentID, in: session, project: project, origin: origin, next: next, notes: notes)
            if origin == nil { await titleAgent(agentID, from: notes?.personText ?? text, in: session) }
            await notePersonTurn(text, origin: origin, agent: agentID, in: session)
            return
        }
        queueOperations.insert(session.id)
        defer { queueOperations.remove(session.id) }
        if inTurn { await afterTurnCheck?() }
        let queuedID = try await agents.enqueuePrompt(text, attachments: attachments, origin: origin, next: next, notes: notes, agent: agentID, in: session)
        // Page notes (#1644) wait behind a request: they answer nothing the agent asked.
        let waits = if notes == nil { false } else { await agents.hasPendingRequest(agentID) }
        if inTurn, delivery == .now, declining == nil, !waits, await agents.deliverQueued(queuedID, agent: agentID, in: session) {
            if queue.paused { await agents.setQueuePaused(false, agent: agentID, in: session) }
            return
        }
        if inTurn {
            if queue.paused { await agents.setQueuePaused(false, agent: agentID, in: session) }
        }
        if let declining { await declineAndSendNext(declining, sending: queuedID, agent: agentID, in: session) }
        if inTurn {
            // The turn may have ended while this joined the queue, and its settle, finding nothing queued then, left without
            // the guard: nothing else would start this prompt, so it starts now (as a new send resumes the queue).
            guard await !agents.isInTurn(agentID) else { return }
        }
        // Idle with prompts queued: the queue was paused, or a turn's settle is about to run (it then finds a turn running and
        // leaves it). Either way the oldest prompt goes first and this one waits its turn.
        do {
            try await dispatchHead(agentID, in: session, project: project)
        } catch {
            _ = try? await agents.removeQueued(queuedID, agent: agentID, in: session)
            throw error
        }
    }

    /// A typed message sent over a pending request (#930), already queued as `queuedID` (so a full queue declines
    /// nothing): while `requestID` is pending, the turn is interrupted and every request denied, and the message becomes a
    /// Send now at the head of the queue. A request that is gone changes nothing: a plain prompt. Under the session's guard,
    /// so the interrupted turn's settle finds the queue already in order.
    private func declineAndSendNext(_ requestID: String, sending queuedID: String, agent agentID: AgentID, in session: Session) async {
        let armed = sendNowArmed[agentID]
        // Armed before the interrupt, as `queueSendNow`.
        sendNowArmed[agentID] = queuedID
        guard await agents.decline(requestID, of: agentID) else {
            sendNowArmed[agentID] = armed
            return
        }
        try? await agents.moveQueuedToHead(queuedID, agent: agentID, in: session)
    }

    /// Makes queued prompt `target.id` the next turn. While a turn runs it is interrupted, and its end (whatever the outcome)
    /// starts this prompt if it is still queued then; otherwise the prompt starts now, and a start that fails answers with
    /// its error (the prompt back at the head, the queue paused). `notFound` if it isn't queued.
    /// `target.deliver` (#1512): a running turn takes it instead of being interrupted; when it can't, the turn's end starts
    /// it. A delivered message is taken back before the turn is interrupted (`invalidRequest` once the turn read it).
    public func queueSendNow(_ target: QueuedPromptTarget) async throws {
        let session = try await sessionForQueue(target.agentID)
        try await beginOperation(on: session.id)
        queueOperations.insert(session.id)
        defer {
            queueOperations.remove(session.id)
            endOperation(on: session.id)
        }
        guard let current = await store.session(session.id), let project = await store.project(current.projectID),
              let agent = current.agents.first(where: { $0.id == target.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        guard await agents.hasQueued(target.id, agent: agent.id, in: current) else {
            throw ProtocolError(code: .notFound, message: "No queued prompt \(target.id)")
        }
        switch current.status {
        case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default: break
        }
        if !draining, target.deliver != true { try await agents.recallDelivered(target.id, agent: agent.id, in: current) }
        try await agents.moveQueuedToHead(target.id, agent: agent.id, in: current)
        // Draining (#494): first in line after the restart, but nothing interrupted or started now.
        guard !draining else { return }
        if target.deliver == true, await agents.isInTurn(agent.id) {
            let delivered = await agents.deliverQueued(target.id, agent: agent.id, in: current)
            let queue = await agents.queue(of: agent.id, in: current)
            if delivered || queue.items.contains(where: { $0.id == target.id && $0.isDelivered }) {
                if queue.paused { await agents.setQueuePaused(false, agent: agent.id, in: current) }
                return
            }
            // Its end starts it, whatever the outcome (it may be winding down from an interrupt). Ended meanwhile: now, below.
            if await agents.isInTurn(agent.id) {
                sendNowArmed[agent.id] = target.id
                return
            }
        }
        if await agents.isInTurn(agent.id) {
            // Armed before the interrupt: the turn may end at any moment from here on, and its end must find it armed.
            sendNowArmed[agent.id] = target.id
            try await agents.interrupt(agent.id)
        } else {
            try await dispatchHead(agent.id, in: current, project: project)
        }
    }

    /// Removes queued prompt `target.id`; `notFound` if it isn't queued (dispatched or removed meanwhile). A delivered one is
    /// taken back from the provider first (`invalidRequest` once a turn read it, #1512).
    public func queueCancel(_ target: QueuedPromptTarget) async throws {
        let session = try await sessionForQueue(target.agentID)
        try await agents.recallDelivered(target.id, agent: target.agentID, in: session)
        let removed = try await agents.removeQueued(target.id, agent: target.agentID, in: session)
        if removed.origin == .agentCompaction { await agents.removeAgentFollowUps(agent: target.agentID, in: session) }
        await noteUnread(removed, agent: target.agentID)
    }

    /// Takes queued prompt `target.id` out of the queue and answers its text, for the composer to edit; `notFound` if it
    /// isn't queued (dispatched or removed meanwhile).
    public func queueTake(_ target: QueuedPromptTarget) async throws -> QueueTaken {
        let session = try await sessionForQueue(target.agentID)
        // Its text is the prompt made from page notes (#1644), not something the person wrote: nothing for a composer.
        if await agents.queue(of: target.agentID, in: session).items.contains(where: { $0.id == target.id && $0.notes != nil }) {
            throw ProtocolError(code: .invalidRequest, message: "A message made from page notes can't be edited. Cancel it instead.")
        }
        try await agents.recallDelivered(target.id, agent: target.agentID, in: session)
        let taken = try await agents.removeQueued(target.id, agent: target.agentID, in: session)
        if taken.origin == .agentCompaction { await agents.removeAgentFollowUps(agent: target.agentID, in: session) }
        await noteUnread(taken, agent: target.agentID)
        return QueueTaken(text: taken.text, attachments: taken.attachments)
    }

    private func sessionForQueue(_ agentID: AgentID) async throws -> Session {
        guard let session = await store.session(containingAgent: agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        return session
    }

    /// A turn of `agentID` settled (`AgentSupervisor.setTurnSettledHandler`). With prompts queued: an armed Send now whose
    /// prompt is still queued starts that prompt (any end); otherwise a successful end of an unpaused queue starts the head,
    /// and any other end pauses the queue (so a Send now whose prompt was cancelled or taken meanwhile sends nothing else). A session that is gone
    /// or archived changes nothing; a missing workspace only pauses. Waits for the session's guard rather than
    /// being refused, but only when there is something to do, so an empty queue never holds a prompt off. (A prompt that joins
    /// the queue after this found it empty starts the head itself: `deliver` checks the turn again.) `turn`: the agent's
    /// `turnsStarted` when this turn ended (nil: unchecked); a later turn's start makes this settle leave the queue alone.
    func turnSettled(_ agentID: AgentID, session sessionID: SessionID, succeeded: Bool, housekeeping: Bool = false, turn: Int? = nil) async {
        await settleQueue(agentID, session: sessionID, succeeded: succeeded, housekeeping: housekeeping, turn: turn)
        // Events that came in during the turn go out as one turn (#700), unless the queue just started the next one.
        if succeeded {
            await deliverChildEvents(to: sessionID, only: agentID)
            await deliverSessionMessages(to: sessionID, only: agentID)
        }
        await settleReturned(agentID, session: sessionID, succeeded: succeeded, turn: turn)
        if succeeded, !housekeeping { await settleLanding(agentID, session: sessionID, turn: turn) }
    }

    private func settleQueue(_ agentID: AgentID, session sessionID: SessionID, succeeded: Bool, housekeeping: Bool, turn: Int?) async {
        // A continuation that ran to its end (#494) is never mistaken for one a restart cut short.
        if !housekeeping, !shuttingDown { await clearContinuationMark(agentID, session: sessionID) }
        guard !shuttingDown, let session = await store.session(sessionID), session.status != .archived else {
            sendNowArmed.removeValue(forKey: agentID)
            return
        }
        // A session named from a thin prompt is named again from this turn's reply (#303); the namer runs it on its own.
        // A housekeeping turn (#449) has no reply to name from.
        // Also while the name is pending: the create-time naming (an issue lookup can take 5 s) may arm the marker yet; the
        // namer holds the attempt until that naming ends and re-checks the marker (#612).
        // Never from an agent another one added (#1454): its prompt is a side task, not the person's words.
        let isAdded = session.agents.first { $0.id == agentID }?.addedBy != nil
        if succeeded, !housekeeping, !isAdded, session.retitle != nil || session.namePending == true {
            await namer?.retitle(session: sessionID, agent: agentID)
        }
        // A transcript is written only once the agent ran: a name given before (or one the agent's own `/rename` replaced)
        // reaches it now (#835; nothing when it already says it).
        if !housekeeping, let project = await store.project(session.projectID) {
            await agents.titleConversations(of: session, project: project, only: agentID)
        }
        if succeeded, !housekeeping { await autoCompactIfLarge(agentID, in: session) }
        let queued = await !agents.queue(of: agentID, in: session).isEmpty
        guard queued || sendNowArmed[agentID] != nil else { return }
        await waitForOperation(on: sessionID)
        queueOperations.insert(sessionID)
        defer {
            queueOperations.remove(sessionID)
            endOperation(on: sessionID)
        }
        guard !shuttingDown, let current = await store.session(sessionID), current.status != .archived,
              let project = await store.project(current.projectID),
              current.agents.contains(where: { $0.id == agentID }) else {
            sendNowArmed.removeValue(forKey: agentID)
            return
        }
        // A turn started while this waited (a prompt dispatched the head): that turn settles on its own, and a Send now
        // armed during it is its own. Also once it ended: this settle, run after that one's, would pause the queue on an
        // interrupted outcome the newer turn already moved past (#1161).
        guard await !agents.isInTurn(agentID) else { return }
        if let turn, await agents.turnsStarted(agentID) != turn { return }
        let armed = sendNowArmed.removeValue(forKey: agentID)
        let queue = await agents.queue(of: agentID, in: current)
        guard !queue.isEmpty else { return }
        // A workspace found missing since the turn ended: nothing can start, so the queue waits paused.
        guard current.status != .missing else {
            await agents.setQueuePaused(true, agent: agentID, in: current)
            return
        }
        if draining, armed != nil || (succeeded && !queue.paused) {
            // Held for after the restart (#494): the queue stays running, so it goes on there (or on a cancel).
            return
        } else if let armed, queue.items.contains(where: { $0.id == armed }) {
            // Still queued: the head unless a later Send now moved another first (that one is armed now, not this).
            try? await agents.moveQueuedToHead(armed, agent: agentID, in: current)
            try? await dispatchHead(agentID, in: current, project: project)
        } else if succeeded && !queue.paused {
            try? await dispatchHead(agentID, in: current, project: project)
        } else {
            await agents.setQueuePaused(true, agent: agentID, in: current)
        }
    }

    /// Sends the head of a queue a drain held (#494: after its restart, or once it is cancelled), as a successful turn end
    /// would: under the session's guard, only while the queue runs, the agent is idle and its session usable.
    /// A start that fails pauses the queue (`dispatchHead`), logged only.
    func startHeldQueue(_ agentID: AgentID) async {
        guard !shuttingDown, !draining, let session = await store.session(containingAgent: agentID), session.status != .archived else { return }
        await waitForOperation(on: session.id)
        queueOperations.insert(session.id)
        defer {
            queueOperations.remove(session.id)
            endOperation(on: session.id)
        }
        guard !shuttingDown, !draining, let current = await store.session(session.id), current.status != .archived,
              let project = await store.project(current.projectID), current.agents.contains(where: { $0.id == agentID }),
              await !agents.isInTurn(agentID) else { return }
        let queue = await agents.queue(of: agentID, in: current)
        guard !queue.isEmpty, !queue.paused else { return }
        // A missing workspace: nothing can start, so the queue waits paused (as a settle leaves it).
        guard current.status != .missing else {
            await agents.setQueuePaused(true, agent: agentID, in: current)
            return
        }
        try? await dispatchHead(agentID, in: current, project: project)
    }

    /// Starts the queue's head as the next turn, under the guard the caller holds. A turn that can't start (a launch failure,
    /// an unavailable account) puts the prompt back at the head, pauses the queue and throws the start's error: a request
    /// that triggered the dispatch answers with it, a settle only logs it (the failure is also recorded on the agent as any
    /// prompt's is).
    private func dispatchHead(_ agentID: AgentID, in session: Session, project: Project) async throws {
        sendNowArmed.removeValue(forKey: agentID)
        guard let head = await agents.popQueueHead(agent: agentID, in: session) else { return }
        do {
            try await agents.startTurn(
                head.text, attachments: head.attachments ?? [], agent: agentID, in: session, project: project, queued: head.id, origin: head.origin,
                next: head.next, notes: head.notes
            )
            await agents.finishDispatch(agent: agentID, in: session)
            await notePersonTurn(head.text, origin: head.origin, agent: agentID, in: session)
        } catch {
            queueLogger.error("Couldn't start a queued prompt of \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
            await agents.restoreQueueHead(head, agent: agentID, in: session)
            if (error as? ProtocolError)?.code == .attachmentNotFound { await agents.noteMissingAttachments(of: head, agent: agentID, in: session) }
            throw error
        }
    }
}
