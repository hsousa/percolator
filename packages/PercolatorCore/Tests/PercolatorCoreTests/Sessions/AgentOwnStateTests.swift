import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1454, ADR 0056: two agents in one session keep their own account, unread mark and outcome.
@Suite(.timeLimit(.minutes(1))) struct AgentOwnStateTests {
    private struct Pair {
        let f: ManagerFixture
        let session: Session
        var first: AgentID { session.agents[0].id }
        var second: AgentID { session.agents[1].id }

        func agent(_ id: AgentID) async throws -> Agent {
            try #require(await f.store.session(session.id)?.agents.first { $0.id == id })
        }
    }

    private func pair(accounts: [AccountID?] = [nil, nil]) async throws -> Pair {
        let f = try await ManagerFixture.make()
        return try await pair(f, accounts: accounts)
    }

    private func pair(_ f: ManagerFixture, accounts: [AccountID?] = [nil, nil]) async throws -> Pair {
        let created = try await f.rootSession()
        let session = try await f.store.updateSession(created.id) {
            $0.agents.append(Agent(id: AgentID(host: ManagerFixture.host, local: "second"), conversationID: nil, previousConversationIDs: []))
            for (index, account) in accounts.enumerated() { $0.agents[index].accountID = account }
        }
        return Pair(f: f, session: session)
    }

    private func report(_ p: Pair, _ state: SessionOutcomeState, by agent: AgentID?) async throws -> Session {
        try await p.f.manager.reportSession(SessionReportParams(sessionID: p.session.id, state: state, summary: "s", confirm: true), agent: agent)
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch { return (error as? ProtocolError)?.code }
    }

    // MARK: Unread and outcome

    @Test func aTurnTouchesOnlyItsOwnAgentsMarkAndReport() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        await p.f.agents.recordForTesting(.turnStarted, agent: p.first, session: p.session.id)
        await p.f.agents.recordForTesting(.turnEnded(succeeded: true), agent: p.first, session: p.session.id)
        _ = try await report(p, .blocked, by: p.first)
        #expect(try await p.agent(p.first).unread)
        #expect(try await !p.agent(p.second).unread)

        await p.f.agents.recordForTesting(.turnStarted, agent: p.second, session: p.session.id)
        let during = try await p.agent(p.first)
        #expect(during.unread && during.outcome?.state == .blocked, "another agent's turn clears neither")
        await p.f.agents.recordForTesting(.turnEnded(succeeded: true), agent: p.second, session: p.session.id)
        #expect(try await p.agent(p.second).unread)

        await p.f.agents.recordForTesting(.turnStarted, agent: p.first, session: p.session.id)
        let restarted = try await p.agent(p.first)
        #expect(!restarted.unread && restarted.outcome == nil)
        #expect(try await p.agent(p.second).unread)
    }

    @Test func seeingOneAgentLeavesTheOtherUnread() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        try await p.f.store.updateSession(p.session.id) { for index in $0.agents.indices { $0.agents[index].unread = true } }
        let seen = try await p.f.manager.markSeen(SessionSeenParams(sessionID: p.session.id, agentID: p.second))
        #expect(seen.agents.map(\.unread) == [true, false])
        let all = try await p.f.manager.markSeen(SessionSeenParams(sessionID: p.session.id))
        #expect(!all.unread)
    }

    @Test func aReportIsItsCallersAndSeveralAgentsNeedOne() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        _ = try await report(p, .done, by: p.first)
        let both = try await report(p, .failed, by: p.second)
        #expect(both.agents.map(\.outcome?.state) == [.done, .failed])
        #expect(await code { try await report(p, .blocked, by: nil) } == .invalidRequest)
        #expect(await code { try await report(p, .blocked, by: AgentID(host: ManagerFixture.host, local: "ghost")) } == .notFound)
        #expect(await p.f.store.session(p.session.id) == both)
    }

    /// A child (or any session) is finished only once each of its agents is.
    @Test func anUnfinishedAgentKeepsTheSessionUnfinished() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        #expect(SessionManager.isUnfinished(try await report(p, .done, by: p.first)))
        #expect(!SessionManager.isUnfinished(try await report(p, .handoff, by: p.second)))
        #expect(SessionManager.isUnfinished(try await report(p, .blocked, by: p.first)))
    }

    @Test func aFinishedAgentIsNotCompactedButItsNeighbourIs() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        try await p.f.store.updateSession(p.session.id) { for index in $0.agents.indices { $0.agents[index].conversationID = "c\(index)" } }
        let session = try await report(p, .done, by: p.first)
        let skips = session.agents.map { IdleCompactionRules.skip(session: session, agent: $0, enabled: true, usage: nil, now: ManagerFixture.now) }
        #expect(skips == [.finished, nil])
    }

    /// Landing (#1366) is read from the checkout the agents share: it is the agent's whose turn landed it alone.
    @Test func landingIsInferredForTheAgentWhoseTurnLanded() async throws {
        let (f, id, first, second, land) = try await landingPair()
        defer { f.temp.remove() }
        await f.manager.takeLandingBaseline(first, session: id)
        try await land()
        await f.manager.settleLanding(first, session: id, turn: nil)
        await f.manager.settleLanding(second, session: id, turn: nil)
        let outcomes = await f.store.session(id)?.agents.map(\.outcome)
        #expect(outcomes?[0]?.isInferred == true)
        #expect(outcomes?[1] == nil)
    }

    /// Two turns at once in one checkout: who landed it can't be told, so neither is called done, whoever ends last.
    @Test(arguments: [true, false])
    func overlappingTurnsInferNothing(firstEndsLast: Bool) async throws {
        let (f, id, first, second, land) = try await landingPair()
        defer { f.temp.remove() }
        try await f.store.updateSession(id) { $0.agents[0].turn = .running }
        await f.manager.takeLandingBaseline(first, session: id)
        try await f.store.updateSession(id) { $0.agents[1].turn = .running }
        await f.manager.takeLandingBaseline(second, session: id)
        try await land()
        for index in firstEndsLast ? [1, 0] : [0, 1] {
            try await f.store.updateSession(id) { $0.agents[index].turn = nil }
            await f.manager.settleLanding(index == 0 ? first : second, session: id, turn: nil)
        }
        #expect(await f.store.session(id)?.agents.map(\.outcome) == [nil, nil])
    }

    private func landingPair() async throws -> (ManagerFixture, SessionID, AgentID, AgentID, land: () async throws -> Void) {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let created = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        guard case let .worktree(path, branch?, _, _) = created.workspace else { throw POSIXError(.EINVAL) }
        let second = AgentID(host: ManagerFixture.host, local: "second")
        try await f.store.updateSession(created.id) {
            $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: []))
        }
        return (f, created.id, created.agents[0].id, second, {
            try await GitFixture.commitFile("a.txt", in: URL(fileURLWithPath: path, isDirectory: true))
            try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)
        })
    }

    /// Git ran while the person archived the session (or closed the agent): refused, not reported as stored.
    @Test func aReportThatCantBeStoredIsRefused() async throws {
        let p = try await pair()
        defer { p.f.temp.remove() }
        let outcome = SessionOutcome(state: .done, summary: "late", at: ManagerFixture.now)
        let gone = AgentID(host: ManagerFixture.host, local: "gone")
        #expect(await code { try await p.f.manager.storeReport(outcome, by: gone, in: p.session.id) } == .invalidRequest)
        try await p.f.store.updateSession(p.session.id) { $0.status = .archived }
        #expect(await code { try await p.f.manager.storeReport(outcome, by: p.first, in: p.session.id) } == .invalidRequest)
        #expect(await p.f.store.session(p.session.id)?.outcome == nil)
    }

    // MARK: Account

    @Test func eachAgentLaunchesAndLimitsUnderItsOwnAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let p = try await pair(f, accounts: [work.id, home.id])
        for (agent, account) in [(p.first, work.id), (p.second, home.id)] {
            let overlay = try await f.agents.accountOverlay(for: agent, in: p.session.id)
            #expect(overlay[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(account)).path)
        }
        await f.agents.recordForTesting(.limitReached(AgentLimit(kind: .session)), agent: p.second, session: p.session.id)
        #expect(await f.store.session(p.session.id)?.agents.map(\.limit?.accountID) == [nil, home.id])

        await f.agents.recordForTesting(.authFailed, agent: p.second, session: p.session.id)
        #expect(await f.accounts.account(home.id)?.needsReauth == true)
        #expect(await f.accounts.account(work.id)?.needsReauth == false)
    }

    @Test func anAccountAnyAgentUsesIsInUse() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let gone = try await f.accounts.create(label: "Gone")
        let kept = try await f.accounts.create(label: "Kept")
        let p = try await pair(f, accounts: [kept.id, gone.id])
        let service = f.accountService()
        #expect(await code { try await service.remove(gone.id, force: false) } == .accountInUse)
        _ = try await f.manager.closeAgent(AgentCloseParams(agentID: p.second))
        #expect(await code { try await service.remove(gone.id, force: false) } == .accountInUse, "a closed agent's transcript is in there")
        _ = try await f.manager.reopenAgent(AgentTarget(agentID: p.second))
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: p.session.id, removeWorktree: false, force: true))
        try await f.accounts.remove(gone.id)
        let restored = try await f.manager.unarchiveSession(SessionTarget(sessionID: p.session.id))
        #expect(restored.agents.map(\.accountID) == [kept.id, nil], "only the pin whose account is gone is cleared")
    }
}
