import Foundation
import os
import PercolatorProtocol

private let queueLogger = Logger(subsystem: "dev.percolator.daemon", category: "prompt-queue")

/// The daemon-owned prompt queue (#148): prompts sent while an agent was busy, held in memory (`queues`), persisted per agent
/// (`PromptQueueLog`) and published to followers as `AgentEvent.queueChanged`. Only a dispatch's two ends
/// (`finishDispatch`, `restoreQueueHead`) suspend, to wait for the conversation store.
extension AgentSupervisor {
    /// The agent's queue, loaded from its log on first use (a stored queue comes back paused).
    func queue(of agentID: AgentID, in session: Session) -> PromptQueue {
        if let cached = queues[agentID] { return cached }
        var loaded = PromptQueue()
        do { loaded = try queueLog(for: session)?.load(agentID) ?? loaded } catch {
            unreadQueues.insert(agentID)
            queueLogger.error("Couldn't read the queue of \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        queues[agentID] = loaded
        return loaded
    }

    /// Applies `change` to the agent's queue, persists it and publishes it when it changed. A failed write is logged and
    /// never thrown: the queue lives on in memory. A throwing `change` leaves the queue as it was.
    @discardableResult
    func mutateQueue(_ agentID: AgentID, in session: Session, _ change: (inout PromptQueue) throws -> Void) rethrows -> PromptQueue {
        let before = queue(of: agentID, in: session)
        var after = before
        try change(&after)
        guard after != before else { return before }
        queues[agentID] = after
        storeQueue(after, of: agentID, in: session)
        hub.publish(.queueChanged(after), for: agentID)
        return after
    }

    private func storeQueue(_ queue: PromptQueue, of agentID: AgentID, in session: Session) {
        guard !unreadQueues.contains(agentID) else { return }
        do {
            try queueLog(for: session)?.write(queue, for: agentID, resume: holdsQueuesForRestart, dispatching: dispatching[agentID])
        } catch {
            queueLogger.error("Couldn't store the queue of \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Installs who hears of each settled turn: `.turnEnded` (succeeded or not) and an `.exited` that ended a turn (never
    /// succeeded). Told after the store recorded the update, from a task of its own: a runner's `startTurn` waits for its
    /// updates to be recorded, so the handler (which may start a turn) is never awaited inside `record`.
    /// `housekeeping`: the turn was the daemon's own (#449), settling as succeeded whatever its outcome. `turn`: the agent's
    /// `turnsStarted` when the turn ended (#1161).
    /// Installs who hears of each news turn's start (#1366: the checkout before the turn).
    func setTurnStartedHandler(_ handler: (@Sendable (AgentID, SessionID) async -> Void)?) { turnStartedHandler = handler }

    func setTurnSettledHandler(_ handler: (@Sendable (AgentID, SessionID, _ succeeded: Bool, _ housekeeping: Bool, _ turn: Int) async -> Void)?) {
        turnSettledHandler = handler
    }

    /// Whether `update` settles the agent's turn (nil: it doesn't), keeping `agentsInTurn` in step: a turn's end settles
    /// with its outcome, an exit settles (unsuccessfully) only a turn that was running.
    func settlement(of update: AgentRunnerUpdate, agent agentID: AgentID) -> Bool? {
        switch update {
        case .turnStarted, .quietTurnStarted:
            agentsInTurn.insert(agentID)
            turnStarts[agentID, default: 0] += 1
            return nil
        case .turnEnded(let succeeded):
            agentsInTurn.remove(agentID)
            return succeeded
        case .quietTurnEnded:
            // Prompts queued behind a task's progress turn go once it ends (#484).
            agentsInTurn.remove(agentID)
            return true
        case .exited:
            return agentsInTurn.remove(agentID) != nil ? false : nil
        default:
            return nil
        }
    }

    func setChildSignalHandler(_ handler: (@Sendable (SessionID, AgentID, ChildSignal) async -> Void)?) {
        childSignalHandler = handler
    }

    /// A stored `update` that says the session's agent needs the person (a new request) or crashed (not a stop or a restart)
    /// is told to the handler off the update's path (#700); only for a session that has a parent or an agent another one added.
    func announceChildSignal(for update: AgentRunnerUpdate, agent agentID: AgentID, session: Session) {
        guard let handler = childSignalHandler, session.status != .archived,
              session.parentID != nil || session.agents.first(where: { $0.id == agentID })?.addedBy != nil else { return }
        let signal: ChildSignal
        switch update {
        case .pendingRequest(let summary?): signal = .needsYou(summary)
        case .exited(let exit?) where exit.reason != .daemonRestart: signal = .crashed(exit)
        default: return
        }
        let id = session.id
        Task { await handler(id, agentID, signal) }
    }

    func announceSettled(_ agentID: AgentID, session sessionID: SessionID, succeeded: Bool, housekeeping: Bool = false) {
        guard let handler = turnSettledHandler else { return }
        let turn = turnsStarted(agentID)
        Task { await handler(agentID, sessionID, succeeded, housekeeping, turn) }
    }

    /// How many turns of the agent were recorded starting; a settle compares it with its own `turn`.
    func turnsStarted(_ agentID: AgentID) -> Int { turnStarts[agentID] ?? 0 }

    /// Appends `text` as a new queued prompt and returns its id; `invalidRequest` when the queue already holds
    /// `PromptQueue.maxItems`, or when `text` would take it past `PromptQueue.maxTotalTextBytes` (the queue is unchanged, so
    /// the composer keeps the text).
    @discardableResult
    func enqueuePrompt(
        _ text: String, attachments: [PromptAttachment] = [], origin: PromptOrigin? = nil, next: String? = nil, notes: PromptNotes? = nil,
        agent agentID: AgentID, in session: Session
    ) throws -> String {
        let item = QueuedPrompt(
            id: UUID().uuidString.lowercased(), text: text, queuedAt: now(), attachments: attachments.isEmpty ? nil : attachments, origin: origin, next: next,
            notes: notes)
        try mutateQueue(agentID, in: session) { queue in
            guard queue.items.count < PromptQueue.maxItems else {
                throw ProtocolError(code: .invalidRequest, message: "The queue is full (\(PromptQueue.maxItems) messages)")
            }
            guard queue.hasRoom(for: text, notes: notes) else { throw Self.tooLongToQueue }
            queue.items.append(item)
        }
        return item.id
    }

    static let tooLongToQueue = ProtocolError(
        code: .invalidRequest,
        message: "Too long to queue: queued messages hold at most 1 MB of text in all. Send it once the agent is idle, or cancel a queued message."
    )

    /// Drops the queued follow-ups of an agent-requested compaction (#1333): without their compaction they would tell the
    /// agent a conversation was compacted that wasn't.
    func removeAgentFollowUps(agent agentID: AgentID, in session: Session) {
        guard queue(of: agentID, in: session).items.contains(where: { $0.origin == .agentFollowUp }) else { return }
        mutateQueue(agentID, in: session) { queue in
            queue.items.removeAll { $0.origin == .agentFollowUp }
            if queue.isEmpty { queue.paused = false }
        }
    }

    /// Whether the agent's queue holds `id`.
    func hasQueued(_ id: String, agent agentID: AgentID, in session: Session) -> Bool {
        queue(of: agentID, in: session).items.contains { $0.id == id }
    }

    /// Moves `id` to the head of the queue; `notFound` if it isn't queued.
    func moveQueuedToHead(_ id: String, agent agentID: AgentID, in session: Session) throws {
        try mutateQueue(agentID, in: session) { queue in
            guard let index = queue.items.firstIndex(where: { $0.id == id }) else { throw Self.notQueued(id) }
            queue.items.insert(queue.items.remove(at: index), at: 0)
        }
    }

    /// Takes `id` out of the queue and returns it; `notFound` if it isn't queued (dispatched or removed meanwhile). An emptied
    /// queue is no longer paused.
    func removeQueued(_ id: String, agent agentID: AgentID, in session: Session) throws -> QueuedPrompt {
        // Read and change in one synchronous stretch of the actor: nothing can come between them.
        guard let item = queue(of: agentID, in: session).items.first(where: { $0.id == id }) else { throw Self.notQueued(id) }
        mutateQueue(agentID, in: session) { queue in
            queue.items.removeAll { $0.id == id }
            if queue.isEmpty { queue.paused = false }
        }
        return item
    }

    /// Takes the head out of the queue to be the next turn, and unpauses what is left; nil when the queue is empty. Stored,
    /// it stays at the head until the transaction writing its conversation row removes it (#1002): a crash before that
    /// loads it queued and paused. The caller ends the dispatch with `finishDispatch` or `restoreQueueHead`.
    func popQueueHead(agent agentID: AgentID, in session: Session) -> QueuedPrompt? {
        guard let head = queue(of: agentID, in: session).items.first?.undelivered else { return nil }
        dispatching[agentID] = head
        mutateQueue(agentID, in: session) { queue in
            queue.items.removeFirst()
            queue.paused = false
        }
        return head
    }

    /// The popped head's turn started: waits for its row, then stores the queue without it (already so when the row's
    /// transaction committed; this covers a prompt that has no row, or whose row couldn't be saved).
    func finishDispatch(agent agentID: AgentID, in session: Session) async {
        await conversations.sync()
        guard dispatching.removeValue(forKey: agentID) != nil else { return }
        storeQueue(queue(of: agentID, in: session), of: agentID, in: session)
    }

    /// Puts back a head whose turn couldn't start, and pauses the queue.
    func restoreQueueHead(_ item: QueuedPrompt, agent agentID: AgentID, in session: Session) async {
        dispatching[agentID] = nil
        mutateQueue(agentID, in: session) { queue in
            queue.items.insert(item, at: 0)
            queue.paused = true
        }
        // A row written before the start failed also removes the stored head: stored again once that is applied.
        await conversations.sync()
        storeQueue(queue(of: agentID, in: session), of: agentID, in: session)
    }

    /// Pauses or resumes the agent's queue; an empty queue is never paused.
    func setQueuePaused(_ paused: Bool, agent agentID: AgentID, in session: Session) {
        mutateQueue(agentID, in: session) { queue in queue.paused = paused && !queue.isEmpty }
    }

    /// A drain (#494) is about to restart: every running queue (loaded, non-empty, not paused) of `sessions`' agents is
    /// stored to load running in the next daemon, which sends it on. A failed write is logged (that queue loads paused), and
    /// so does a queue with a prompt still being dispatched.
    func holdQueuesForRestart(in sessions: [Session]) {
        holdsQueuesForRestart = true
        for session in sessions where session.status != .archived {
            for agent in session.agents {
                guard let queue = queues[agent.id], !queue.isEmpty, !queue.paused else { continue }
                storeQueue(queue, of: agent.id, in: session)
            }
        }
    }

    /// Agents of `sessions` whose queue, stored or in memory, is running and non-empty (a drain held it, #494).
    func runningQueues(in sessions: [Session]) -> [AgentID] {
        var running: [AgentID] = []
        for session in sessions where session.status != .archived {
            for agent in session.agents {
                let queue = queue(of: agent.id, in: session)
                if !queue.isEmpty, !queue.paused { running.append(agent.id) }
            }
        }
        return running
    }

    private static func notQueued(_ id: String) -> ProtocolError {
        ProtocolError(code: .notFound, message: "No queued prompt \(id)")
    }

    /// Forgets the agent's queue (memory and row); followers are told an empty queue if it held prompts.
    func dropQueue(_ agentID: AgentID, in session: Session) {
        let held = queues.removeValue(forKey: agentID) ?? queueLog(for: session)?.read(agentID) ?? PromptQueue()
        dispatching[agentID] = nil
        unreadQueues.remove(agentID)
        do { try queueLog(for: session)?.remove(agentID) } catch {
            queueLogger.error("Couldn't remove the queue of \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        if !held.isEmpty { hub.publish(.queueChanged(PromptQueue()), for: agentID) }
    }
}
