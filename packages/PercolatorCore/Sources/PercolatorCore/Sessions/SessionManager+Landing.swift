import Foundation
import PercolatorProtocol

/// A session's checkout as a news turn started (#1366): its `HEAD` and what it still held to land.
struct LandingBaseline: Equatable, Sendable {
    let head: String?
    let pending: PendingWork
}

/// Inferred outcomes (#1366): an agent that never calls `session_report` leaves finished work looking unfinished. When
/// a successful turn ends with no report, no background task running and the checkout landed by that turn (it held work
/// to land as the turn started, or a worktree's `HEAD` moved during it; now nothing is uncommitted and every commit is on
/// the base branch or a remote: `pendingWork`), the daemon stores `done` marked `inferred`. A root session counts only
/// work it held at the start: its `HEAD` moves with other sessions' landings. A `handoff` reported while work was unlanded
/// becomes an inferred `done` once a later turn end in the project finds it landed (the person landed it elsewhere); one
/// reported after landing (manual checks) stays. Git failures infer nothing. Memory only: a restart forgets baselines.
extension SessionManager {
    static let inferredSummary = "Landed: nothing uncommitted, every commit on the base branch or a remote"

    /// Records the checkout as a news turn of the agent starts (`AgentSupervisor.turnStartedHandler`). Agents of a session
    /// share the checkout: while another one works too, what lands is no single agent's, so neither keeps a baseline.
    func takeLandingBaseline(_ agentID: AgentID, session sessionID: SessionID) async {
        guard let session = await store.session(sessionID), session.status != .archived,
              let pending = await pendingWork(of: session) else {
            landingBaselines.removeValue(forKey: agentID)
            return
        }
        let head = await checkoutHead(of: session)
        // Read after git: another agent may have started meanwhile.
        let others = await store.session(sessionID)?.agents.filter { $0.id != agentID && Self.isWorking($0) } ?? []
        guard others.isEmpty else {
            for id in others.map(\.id) + [agentID] { landingBaselines.removeValue(forKey: id) }
            return
        }
        landingBaselines[agentID] = LandingBaseline(head: head, pending: pending)
    }

    /// After a successful news turn: infers the agent's outcome, then re-checks the project's waiting hand-offs.
    func settleLanding(_ agentID: AgentID, session sessionID: SessionID, turn: Int?) async {
        await inferLanding(agentID, session: sessionID, turn: turn)
        if let session = await store.session(sessionID) { await recheckHandoffs(in: session.projectID) }
    }

    private func inferLanding(_ agentID: AgentID, session sessionID: SessionID, turn: Int?) async {
        guard !shuttingDown, let baseline = landingBaselines[agentID],
              let session = await store.session(sessionID), Self.mayInfer(agentID, in: session) else { return }
        guard let pending = await pendingWork(of: session), pending.isEmpty else { return }
        let isWorktree = session.workspace != .root
        let moved = isWorktree ? await checkoutHead(of: session) != baseline.head : false
        guard !baseline.pending.isEmpty || moved else { return }
        // A turn started while git ran: that turn decides.
        if let turn, await agents.turnsStarted(agentID) != turn { return }
        guard await !agents.isInTurn(agentID) else { return }
        await storeInferredDone(agentID, in: sessionID)
    }

    /// Hand-offs reported with work unlanded that is now landed become inferred `done`s.
    private func recheckHandoffs(in projectID: ProjectID) async {
        for agentID in handoffsAwaitingLanding {
            guard let session = await store.session(containingAgent: agentID), session.status != .archived,
                  let outcome = session.agents.first(where: { $0.id == agentID })?.outcome,
                  outcome.state == .handoff, !outcome.isInferred else {
                handoffsAwaitingLanding.remove(agentID)
                continue
            }
            guard session.projectID == projectID, Self.mayInfer(agentID, in: session, replacing: .handoff),
                  let pending = await pendingWork(of: session), pending.isEmpty else { continue }
            handoffsAwaitingLanding.remove(agentID)
            await storeInferredDone(agentID, in: session.id, replacing: .handoff)
        }
    }

    /// `report`'s side (#1366): a `handoff` with work left to land waits for it; any other report stops waiting.
    func noteReported(_ state: SessionOutcomeState, by agentID: AgentID, in session: Session) async {
        guard state == .handoff, let pending = await pendingWork(of: session), !pending.isEmpty else {
            handoffsAwaitingLanding.remove(agentID)
            return
        }
        handoffsAwaitingLanding.insert(agentID)
    }

    /// The session idle, none of its agents with a turn or background work (they share the checkout), and the agent without
    /// an outcome (or with the `replacing` one).
    private static func mayInfer(_ agentID: AgentID, in session: Session, replacing: SessionOutcomeState? = nil) -> Bool {
        guard let agent = session.agents.first(where: { $0.id == agentID }) else { return false }
        return session.status == .idle && agent.outcome?.state == replacing
            && !session.agents.contains(where: isWorking)
    }

    private static func isWorking(_ agent: Agent) -> Bool { agent.turn != nil || (agent.runningTasks ?? 0) > 0 }

    /// Never told to a parent session or an adding agent (`noteChildReported`): that channel carries the child agent's own claims.
    private func storeInferredDone(_ agentID: AgentID, in sessionID: SessionID, replacing: SessionOutcomeState? = nil) async {
        let outcome = SessionOutcome(state: .done, summary: Self.inferredSummary, at: now(), inferred: true)
        _ = try? await store.updateSession(sessionID) { session in
            guard Self.mayInfer(agentID, in: session, replacing: replacing),
                  let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
            session.agents[index].outcome = outcome
        }
    }

    /// The checkout's `HEAD` commit; nil without one or on any git failure.
    private func checkoutHead(of session: Session) async -> String? {
        guard let project = await store.project(session.projectID) else { return nil }
        return try? await worktrees.headCommit(of: session.workspace(in: project))
    }
}
