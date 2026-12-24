import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1366: a turn that lands the session's work without a `session_report` leaves an inferred `done`; a `handoff` reported
/// with work unlanded becomes one once the work lands. Driven through the manager's hooks (`takeLandingBaseline` at a news
/// turn's start, `settleLanding` after a successful one) over real git checkouts.
@Suite(.timeLimit(.minutes(1))) struct SessionLandingTests {
    private func worktreeSession(_ f: ManagerFixture) async throws -> (Session, URL, String) {
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, branch?, _, _) = session.workspace else { throw LandingTestError.notAWorktree }
        return (session, URL(fileURLWithPath: path, isDirectory: true), branch)
    }

    private enum LandingTestError: Error { case notAWorktree }

    /// One turn: the baseline as it starts, `work` during it, the settle after it.
    private func turn(_ f: ManagerFixture, _ session: Session, _ work: () async throws -> Void) async throws -> SessionOutcome? {
        await f.manager.takeLandingBaseline(session.agents[0].id, session: session.id)
        try await work()
        await f.manager.settleLanding(session.agents[0].id, session: session.id, turn: nil)
        return await f.store.session(session.id)?.outcome
    }

    // MARK: Worktree

    @Test func aTurnThatCommitsAndMergesIntoTheBaseIsInferredDone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        let outcome = try await turn(f, session) {
            try await GitFixture.commitFile("a.txt", in: worktree)
            try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
        }
        #expect(outcome?.state == .done)
        #expect(outcome?.isInferred == true)
        #expect(outcome?.summary == SessionManager.inferredSummary)
    }

    @Test func aTurnThatLandsWorkCommittedEarlierIsInferredDone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        let outcome = try await turn(f, session) { try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo) }
        #expect(outcome?.isInferred == true)
    }

    @Test func workLeftUnlandedOrUncommittedInfersNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, _) = try await worktreeSession(f)
        #expect(try await turn(f, session) { try await GitFixture.commitFile("a.txt", in: worktree) } == nil)
        #expect(try await turn(f, session) { try GitFixture.write("edited\n", to: "README.md", in: worktree) } == nil)
    }

    /// A turn that only answered (clean before and after, `HEAD` unmoved) landed nothing.
    @Test func aTurnThatChangedNothingInfersNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, _) = try await worktreeSession(f)
        #expect(try await turn(f, session) {} == nil)
    }

    /// Without a baseline (the daemon restarted mid-turn, or a quiet turn came first) nothing is compared.
    @Test func noBaselineInfersNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
        await f.manager.settleLanding(session.agents[0].id, session: session.id, turn: nil)
        #expect(await f.store.session(session.id)?.outcome == nil)
    }

    @Test func theAgentsOwnReportIsNeverReplaced() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        let outcome = try await turn(f, session) {
            try await GitFixture.commitFile("a.txt", in: worktree)
            try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
            _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .blocked, summary: "needs a key"))
        }
        #expect(outcome?.state == .blocked)
        #expect(outcome?.isInferred == false)
    }

    /// Background work still running: the session waits on it, nothing is finished yet.
    @Test func aRunningBackgroundTaskInfersNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        let outcome = try await turn(f, session) {
            try await GitFixture.commitFile("a.txt", in: worktree)
            try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
            _ = try await f.store.updateSession(session.id) { $0.agents[0].runningTasks = 1 }
        }
        #expect(outcome == nil)
    }

    // MARK: Project root

    @Test func aRootTurnThatPushesWhatItHeldIsInferredDone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await GitFixture.addOrigin(to: f.repo)
        let session = try await f.rootSession()
        try await GitFixture.commitFile("a.txt", in: f.repo)
        let outcome = try await turn(f, session) { try await GitFixture.git(["push", "origin", "main"], in: f.repo) }
        #expect(outcome?.isInferred == true)
    }

    /// A root's `HEAD` moves with other sessions' landings: a clean start that ends clean is never read as its own work.
    @Test func aRootTurnStartingCleanInfersNothingEvenWhenHeadMoved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await GitFixture.addOrigin(to: f.repo)
        let session = try await f.rootSession()
        let outcome = try await turn(f, session) {
            try await GitFixture.commitFile("other.txt", in: f.repo)
            try await GitFixture.git(["push", "origin", "main"], in: f.repo)
        }
        #expect(outcome == nil)
    }

    // MARK: Hand-offs

    @Test func aHandoffWithUnlandedWorkBecomesInferredDoneOnceItLands() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .handoff, summary: "run /ptr:done"))
        // A turn elsewhere in the project ends before the work landed: the hand-off stands.
        let other = try await f.rootSession(in: session.projectID)
        _ = try await turn(f, other) {}
        #expect(await f.store.session(session.id)?.outcome?.state == .handoff)
        // The person lands it; the next turn end in the project finds it landed.
        try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
        _ = try await turn(f, other) {}
        let outcome = await f.store.session(session.id)?.outcome
        #expect(outcome?.state == .done)
        #expect(outcome?.isInferred == true)
    }

    /// A hand-off reported with everything landed (manual checks) is the person's next step: it stays.
    @Test func aHandoffReportedAfterLandingStays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, _) = try await worktreeSession(f)
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .handoff, summary: "try it on a device"))
        let other = try await f.rootSession(in: session.projectID)
        _ = try await turn(f, other) {}
        #expect(await f.store.session(session.id)?.outcome?.state == .handoff)
    }

    /// Its agent closed meanwhile (#1454): nobody's hand-off is left to update.
    @Test func aClosedAgentsHandoffStays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree, branch) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .handoff, summary: "run /ptr:done"))
        #expect(await f.manager.handoffsAwaitingLanding == [session.agents[0].id])
        _ = try await f.manager.closeAgent(AgentCloseParams(agentID: session.agents[0].id))
        try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
        let other = try await f.rootSession(in: session.projectID)
        _ = try await turn(f, other) {}
        #expect(await f.manager.handoffsAwaitingLanding.isEmpty)
        #expect(await f.store.session(session.id)?.closedAgents?.first?.outcome?.state == .handoff)
    }
}
