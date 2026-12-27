import Foundation
import PercolatorProtocol
import os

/// The turn that submits its work to the merge queue is not news when it ends (#1639), as one that leaves background work
/// running (`+HeldUnread`): how the work ends is. The hold is the queue entry's own (`MergeQueueEntry.holdsNews`), so a restart
/// keeps it. Only that turn's, and those the agent then starts on its own (a task's end): a later prompt's turn, and one that
/// read a message after the submission, are news at once.
struct LandingNews: Sendable {
    /// Whether news of the agent waits for its work.
    var isHeld: @Sendable (AgentID, Session) async -> Bool
    /// Leaves the turn's news to the agent's work in the queue; false when none is there any more.
    var hold: @Sendable (AgentID, Session) async -> Bool
    /// Nothing held for the session's agent (nil: any) is news any more.
    var drop: @Sendable (AgentID?, Session) async -> Void
}

extension AgentSupervisor {
    private static let landingNewsLogger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    func setLandingNews(_ news: LandingNews) { landingNews = news }

    /// The agent's running turn submitted its work.
    func noteSubmitted(_ agentID: AgentID) {
        if agentsInTurn.contains(agentID) { submittedTurns.insert(agentID) }
    }

    /// The running turn read a message of the person's: its end answers that too.
    func noteSteered(_ agentID: AgentID) { submittedTurns.remove(agentID) }

    /// Before `update` is stored: whether it ends a turn whose news waits for its work to land. `submitted`: it settles one that
    /// submitted its work, or goes on for one.
    func holdsForLanding(_ update: AgentRunnerUpdate, submitted: Bool, agent agentID: AgentID, session sessionID: SessionID) async -> Bool {
        switch update {
        case .quietTurnStarted:
            if await isHeldForLanding(agentID, in: sessionID) { submittedTurns.insert(agentID) }
        case .turnStarted:
            submittedTurns.remove(agentID)
            if selfStartedTurns.remove(agentID) != nil, await isHeldForLanding(agentID, in: sessionID) {
                submittedTurns.insert(agentID)
            } else {
                await dropLandingNews(of: agentID, in: sessionID)
            }
        case .quietTurnEnded:
            // It submitted for the turn before it, whose news still waits for a task (`+HeldUnread`).
            if submitted, heldUnreads[agentID] != nil, await holdForLanding(agentID, in: sessionID) { dropHeldUnread(agent: agentID) }
        case .turnEnded(let succeeded):
            if succeeded, submitted, await holdForLanding(agentID, in: sessionID) { return true }
            await dropLandingNews(of: agentID, in: sessionID)
        default: break
        }
        return false
    }

    private func isHeldForLanding(_ agentID: AgentID, in sessionID: SessionID) async -> Bool {
        guard let landingNews, let session = await store.session(sessionID) else { return false }
        return await landingNews.isHeld(agentID, session)
    }

    /// Whether the submitting turn, just ended well, leaves its news to the landing. A report that asks something of the
    /// person (blocked, failed, a hand-off) is news whatever the queue does.
    func holdForLanding(_ agentID: AgentID, in sessionID: SessionID) async -> Bool {
        guard let landingNews, let session = await store.session(sessionID), session.status != .archived,
              let agent = session.agents.first(where: { $0.id == agentID }), (agent.outcome?.state ?? .done) == .done else { return false }
        return await landingNews.hold(agentID, session)
    }

    func dropLandingNews(of agentID: AgentID?, in sessionID: SessionID) async {
        guard let landingNews, let session = await store.session(sessionID) else { return }
        await landingNews.drop(agentID, session)
    }

    /// The work left the queue: its turn's news now. A turn running by then decides itself, unless it shows nothing (a quiet
    /// one, an idle compaction: no `Agent.turn`).
    func releaseLandingNews(of agentID: AgentID, in sessionID: SessionID) async {
        let inTurn = agentsInTurn.contains(agentID)
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                if inTurn, session.agents[index].turn != nil { return }
                session.agents[index].unread = true
            }
        } catch StateError.unknownSession {
            return
        } catch {
            Self.landingNewsLogger.error("Couldn't set unread for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
