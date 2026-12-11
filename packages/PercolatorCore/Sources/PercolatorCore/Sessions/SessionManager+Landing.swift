import Foundation
import PercolatorProtocol

/// A session's checkout as a news turn started (#1366): its `HEAD` and what it still held to land.
struct LandingBaseline: Equatable, Sendable {
    let head: String?
    let pending: PendingWork
}

/// Inferred outcomes (#1366): an agent that never calls `session_report` leaves a finished session looking unfinished. When
/// a successful turn ends with no report, no background task running and the checkout landed by that turn (it held work
/// to land as the turn started, or a worktree's `HEAD` moved during it; now nothing is uncommitted and every commit is on
/// the base branch or a remote: `pendingWork`), the daemon stores `done` marked `inferred`. A root session counts only
/// work it held at the start: its `HEAD` moves with other sessions' landings. A `handoff` reported while work was unlanded
/// becomes an inferred `done` once a later turn end in the project finds it landed (the person landed it elsewhere); one
/// reported after landing (manual checks) stays. Git failures infer nothing. Memory only: a restart forgets baselines.
extension SessionManager {
    static let inferredSummary = "Landed: nothing uncommitted, every commit on the base branch or a remote"

    /// Records the session's checkout as a news turn starts (`AgentSupervisor.turnStartedHandler`).
    func takeLandingBaseline(_ sessionID: SessionID) async {
        guard let session = await store.session(sessionID), session.status != .archived,
              let pending = await pendingWork(of: session) else {
            landingBaselines.removeValue(forKey: sessionID)
            return
        }
        let head = await checkoutHead(of: session)
        landingBaselines[sessionID] = LandingBaseline(head: head, pending: pending)
    }

    /// After a successful news turn: infers the session's outcome, then re-checks the project's waiting hand-offs.
    func settleLanding(_ agentID: AgentID, session sessionID: SessionID, turn: Int?) async {
        await inferLanding(agentID, session: sessionID, turn: turn)
        if let session = await store.session(sessionID) { await recheckHandoffs(in: session.projectID) }
    }

    private func inferLanding(_ agentID: AgentID, session sessionID: SessionID, turn: Int?) async {
        guard !shuttingDown, let baseline = landingBaselines[sessionID],
              let session = await store.session(sessionID), Self.mayInfer(session) else { return }
        guard let pending = await pendingWork(of: session), pending.isEmpty else { return }
        let isWorktree = session.workspace != .root
        let moved = isWorktree ? await checkoutHead(of: session) != baseline.head : false
        guard !baseline.pending.isEmpty || moved else { return }
        // A turn started while git ran: that turn decides.
        if let turn, await agents.turnsStarted(agentID) != turn { return }
        guard await !agents.isInTurn(agentID) else { return }
        await storeInferredDone(sessionID)
    }

    /// Hand-offs reported with work unlanded that is now landed become inferred `done`s.
    private func recheckHandoffs(in projectID: ProjectID) async {
        for sessionID in handoffsAwaitingLanding {
            guard let session = await store.session(sessionID), session.status != .archived,
                  session.outcome?.state == .handoff, session.outcome?.isInferred == false else {
                handoffsAwaitingLanding.remove(sessionID)
                continue
            }
            guard session.projectID == projectID, Self.mayInfer(session, replacing: .handoff),
                  let pending = await pendingWork(of: session), pending.isEmpty else { continue }
            handoffsAwaitingLanding.remove(sessionID)
            await storeInferredDone(sessionID, replacing: .handoff)
        }
    }

    /// `report`'s side (#1366): a `handoff` with work left to land waits for it; any other report stops waiting.
    func noteReported(_ session: Session, state: SessionOutcomeState) async {
        guard state == .handoff, let pending = await pendingWork(of: session), !pending.isEmpty else {
            handoffsAwaitingLanding.remove(session.id)
            return
        }
        handoffsAwaitingLanding.insert(session.id)
    }

    /// Idle, no agent with a turn or background work, and no outcome (or the `replacing` one).
    private static func mayInfer(_ session: Session, replacing: SessionOutcomeState? = nil) -> Bool {
        session.status == .idle && session.outcome?.state == replacing
            && !session.agents.contains { $0.turn != nil || ($0.runningTasks ?? 0) > 0 }
    }

    /// Never told to a parent session (`noteChildReported`): that channel carries the child agent's own claims.
    private func storeInferredDone(_ sessionID: SessionID, replacing: SessionOutcomeState? = nil) async {
        let outcome = SessionOutcome(state: .done, summary: Self.inferredSummary, at: now(), inferred: true)
        _ = try? await store.updateSession(sessionID) { session in
            guard Self.mayInfer(session, replacing: replacing) else { return }
            session.outcome = outcome
        }
    }

    /// The checkout's `HEAD` commit; nil without one or on any git failure.
    private func checkoutHead(of session: Session) async -> String? {
        guard let project = await store.project(session.projectID) else { return nil }
        return try? await worktrees.headCommit(of: session.workspace(in: project))
    }
}
