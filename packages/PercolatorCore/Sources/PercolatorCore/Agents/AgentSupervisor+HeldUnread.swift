import Foundation
import PercolatorProtocol
import os

/// A turn that ends while a background task still runs (#747) is not news yet ("waiting on the build"): its `unread` is
/// held back. The turn the task's end wakes is the news (it sets `unread` itself). Without one the hold lets go: after
/// `heldUnreadGrace` once the last task stopped, at once when the process exits or the daemon stops, and after
/// `heldUnreadLimit` for a task that never ends (a dev server, a long Monitor), unless the build/test queue still holds a job
/// of the session then (#1366: queued builds wait up to an hour): the hold is armed again for `heldUnreadLimit`. Memory only.
extension AgentSupervisor {
    struct HeldUnread {
        let session: SessionID
        let token: UUID
        let task: Task<Void, Never>
    }

    /// How long a turn's `unread` waits on background work still running before it is set anyway.
    static let heldUnreadLimit: Duration = .seconds(600)
    /// How long a hold waits, once the last task stopped, for the turn Claude wakes for its end (it starts some time after
    /// the task's `task_updated`; letting go at once would post a second `finished` when it ends).
    static let heldUnreadGrace: Duration = .seconds(60)

    private static let heldUnreadLogger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    /// Sets the queue check (`liveSlotJob`); the daemon makes the queue after the supervisor.
    func setLiveSlotJob(_ check: @escaping @Sendable (SessionID) async -> Bool) { liveSlotJob = check }

    /// Holds (for tests).
    var heldUnreadCount: Int { heldUnreads.count }

    /// Whether a turn of `agentID` ending now leaves background work running.
    func hasRunningBackgroundTasks(_ agentID: AgentID) -> Bool {
        books[agentID]?.runningBackgroundKeys.isEmpty == false
    }

    /// Holds (or holds again, with a fresh timer) the agent's `unread` for `delay`.
    func holdUnread(agent agentID: AgentID, session sessionID: SessionID, for delay: Duration) {
        heldUnreads.removeValue(forKey: agentID)?.task.cancel()
        guard !shuttingDown else { return }
        let token = UUID()
        let clock = clock
        let task = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.heldUnreadExpired(token, agent: agentID)
        }
        heldUnreads[agentID] = HeldUnread(session: sessionID, token: token, task: task)
    }

    /// The hold's state after `update` was recorded: a turn start drops it (that turn decides), the last task stopping
    /// shortens it to the grace, the process going away lets go.
    func adjustHeldUnread(after update: AgentRunnerUpdate, agent agentID: AgentID) async {
        guard let held = heldUnreads[agentID] else { return }
        switch update {
        case .turnStarted:
            dropHeldUnread(agent: agentID)
        case .runningTasks(0):
            holdUnread(agent: agentID, session: held.session, for: Self.heldUnreadGrace)
        case .exited:
            await releaseHeldUnread(agent: agentID)
        default:
            break
        }
    }

    func dropHeldUnread(agent agentID: AgentID) {
        heldUnreads.removeValue(forKey: agentID)?.task.cancel()
    }

    /// The person saw `seen`, or every agent of the session when nil (`session.markSeen`): nothing held for it is news any more.
    func dropHeldUnread(session sessionID: SessionID, seen: AgentID?) {
        for (agentID, held) in heldUnreads where held.session == sessionID && (seen == nil || seen == agentID) { dropHeldUnread(agent: agentID) }
    }

    /// Sets the held `unread` (one `finished`) and forgets the hold.
    func releaseHeldUnread(agent agentID: AgentID) async {
        guard let held = heldUnreads.removeValue(forKey: agentID) else { return }
        held.task.cancel()
        do {
            try await store.updateSession(held.session) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].unread = true
            }
        } catch StateError.unknownSession {
            return
        } catch {
            Self.heldUnreadLogger.error("Couldn't set unread for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// At shutdown: the restart stops the tasks, so nothing would ever surface the turns still held.
    func releaseAllHeldUnreads() async {
        for agentID in Array(heldUnreads.keys) { await releaseHeldUnread(agent: agentID) }
    }

    private func heldUnreadExpired(_ token: UUID, agent agentID: AgentID) async {
        guard let held = heldUnreads[agentID], held.token == token, !shuttingDown else { return }
        // A task still running (not the grace after the last one) that the queue still holds a job for: a build or test
        // waiting its turn or running, not a dev server. Asked fresh each time, so a job that ended lets go next time.
        if hasRunningBackgroundTasks(agentID), let liveSlotJob, await liveSlotJob(held.session),
           heldUnreads[agentID]?.token == token, !shuttingDown {
            holdUnread(agent: agentID, session: held.session, for: Self.heldUnreadLimit)
            return
        }
        guard heldUnreads[agentID]?.token == token else { return }
        await releaseHeldUnread(agent: agentID)
    }
}
