import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SidebarRowStateTests {
    private static let project = Fixtures.project("alpha")
    private static let now = Date(timeIntervalSince1970: 1_000)

    private static func pending(_ kind: PendingRequestSummary.Kind = .approval, id: String = "r1") -> PendingRequestSummary {
        PendingRequestSummary(requestID: id, kind: kind, tool: "Bash", detail: "ls")
    }

    private static func row(_ session: Session) -> SidebarModel.Row {
        let model = SidebarModel(projects: [project], sessions: [session], now: now)
        return model.sections[0].rows[0]
    }

    struct Case: CustomTestStringConvertible, Sendable {
        var status: SessionStatus
        var unread = false
        var limited = false
        var kind: PendingRequestSummary.Kind?
        var tasks = 0
        var outcome: SessionOutcomeState?
        var expected: SidebarModel.GlyphState
        var testDescription: String {
            "\(status) unread=\(unread) limited=\(limited) kind=\(String(describing: kind)) tasks=\(tasks) outcome=\(String(describing: outcome)) -> \(expected)"
        }
    }

    static let cases: [Case] = [
        Case(status: .idle, expected: .idle),
        Case(status: .idle, unread: true, expected: .unread),
        Case(status: .idle, unread: true, limited: true, expected: .limited),
        Case(status: .running, expected: .working),
        Case(status: .running, kind: .approval, expected: .working),
        Case(status: .creating, expected: .creating),
        Case(status: .waiting, kind: .approval, expected: .waitingApproval),
        Case(status: .waiting, kind: .question, expected: .waitingQuestion),
        Case(status: .waiting, expected: .waitingQuestion),
        Case(status: .stopped, expected: .stopped),
        Case(status: .missing, expected: .missing),
        // #747: idle with background work running, ranked below unread, waiting and limit.
        Case(status: .idle, tasks: 1, expected: .background),
        Case(status: .idle, unread: true, tasks: 2, expected: .unread),
        Case(status: .idle, limited: true, tasks: 1, expected: .limited),
        Case(status: .running, tasks: 1, expected: .working),
        Case(status: .waiting, kind: .approval, tasks: 1, expected: .waitingApproval),
        Case(status: .stopped, tasks: 1, expected: .stopped),
        // #698: the agent's report shows while the session is idle; it beats unread and background work, nothing else.
        Case(status: .idle, outcome: .done, expected: .done),
        Case(status: .idle, outcome: .blocked, expected: .blocked),
        Case(status: .idle, outcome: .failed, expected: .failed),
        // #1120: the hand-off shows like the other reports.
        Case(status: .idle, outcome: .handoff, expected: .handoff),
        Case(status: .idle, unread: true, outcome: .handoff, expected: .handoff),
        Case(status: .running, outcome: .handoff, expected: .working),
        Case(status: .idle, unread: true, outcome: .done, expected: .done),
        Case(status: .idle, tasks: 1, outcome: .blocked, expected: .blocked),
        Case(status: .idle, limited: true, outcome: .done, expected: .limited),
        Case(status: .running, outcome: .done, expected: .working),
        Case(status: .creating, outcome: .done, expected: .creating),
        Case(status: .waiting, kind: .approval, outcome: .blocked, expected: .waitingApproval),
        Case(status: .stopped, outcome: .done, expected: .stopped),
        Case(status: .missing, outcome: .failed, expected: .missing),
    ]

    @Test(arguments: cases)
    func glyphFollowsStatusBadgeAndPendingKind(_ c: Case) {
        var session = Fixtures.session("g", in: Self.project, status: c.status)
        session.agents[0].unread = c.unread
        if c.limited { session.agents[0].limit = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(60)) }
        if let kind = c.kind { session.agents[0].pendingRequest = Self.pending(kind) }
        if c.tasks > 0 { session.agents[0].runningTasks = c.tasks }
        session.agents[0].outcome = c.outcome.map { SessionOutcome(state: $0, summary: "the summary", at: Self.now) }
        #expect(Self.row(session).glyph == c.expected)
    }

    // MARK: Several agents (ADR 0056)

    private static func outcome(_ state: SessionOutcomeState) -> SessionOutcome { SessionOutcome(state: state, summary: "s", at: now) }

    /// Agents in each resting state, the most urgent first.
    private static func resting() -> [(SidebarModel.GlyphState, Agent)] {
        func agent(_ id: String, _ change: (inout Agent) -> Void) -> Agent {
            var agent = Agent(id: AgentID(host: Fixtures.host, local: id), conversationID: "c", previousConversationIDs: [])
            change(&agent)
            return agent
        }
        return [
            (.limited, agent("limited") { $0.limit = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(60)) }),
            (.blocked, agent("blocked") { $0.outcome = outcome(.blocked) }),
            (.unread, agent("unread") { $0.unread = true }),
            (.handoff, agent("handoff") { $0.outcome = outcome(.handoff) }),
            (.done, agent("done") { ($0.outcome, $0.unread) = (outcome(.done), true) }),
            (.background, agent("background") { $0.runningTasks = 1 }),
            (.idle, agent("idle") { _ in }),
        ]
    }

    /// In any order the agents come: each pair shows the more urgent one.
    @Test func aRowShowsItsMostUrgentAgent() {
        let states = Self.resting()
        for (index, first) in states.enumerated() {
            #expect(SidebarModel.glyph(of: first.1, now: Self.now) == first.0)
            for second in states[index...] {
                for agents in [[first.1, second.1], [second.1, first.1]] {
                    var session = Fixtures.session("g", in: Self.project)
                    session.agents = agents
                    #expect(Self.row(session).glyph == first.0, "\(first.0) beside \(second.0)")
                }
            }
        }
    }

    /// A tab says what its own agent does, never what the session's status says of a neighbour.
    @Test func anAgentsGlyphIsItsOwn() {
        var agent = Self.resting()[2].1
        agent.turn = .running
        #expect(SidebarModel.glyph(of: agent, now: Self.now) == .working)
        agent.turn = .waiting
        #expect(SidebarModel.glyph(of: agent, now: Self.now) == .waitingQuestion)
        agent.pendingRequest = Self.pending(.approval)
        #expect(SidebarModel.glyph(of: agent, now: Self.now) == .waitingApproval)
        (agent.turn, agent.pendingRequest) = (nil, nil)
        agent.lastExit = AgentExit(reason: .crashed, message: "gone", at: Self.now)
        #expect(SidebarModel.glyph(of: agent, now: Self.now) == .stopped)
    }

    @Test func aSessionWithoutAgentsIsIdle() {
        var session = Fixtures.session("g", in: Self.project)
        session.agents = []
        #expect(Self.row(session).glyph == .idle)
    }

    @Test func theRowCarriesTheReportedOutcomeForItsTooltip() {
        var session = Fixtures.session("g", in: Self.project)
        #expect(Self.row(session).outcome == nil)
        session.agents[0].outcome = SessionOutcome(state: .blocked, summary: "needs the key", at: Self.now)
        #expect(Self.row(session).outcome == session.outcome)
    }

    @Test func aBlockedOrFailedReportCountsAsNeedingYouAndADoneOneDoesNot() {
        func rollup(_ state: SessionOutcomeState) -> SidebarModel.Rollup {
            var session = Fixtures.session("g", in: Self.project)
            session.agents[0].outcome = SessionOutcome(state: state, summary: "s", at: Self.now)
            return SidebarModel(projects: [Self.project], sessions: [session], now: Self.now).sections[0].rollup
        }
        #expect(rollup(.blocked).needYou == 1 && rollup(.blocked).worst == .blocked)
        #expect(rollup(.failed).needYou == 1 && rollup(.failed).worst == .failed)
        #expect(rollup(.done).needYou == 0 && rollup(.done).worst == nil)
    }

    /// #1120: a hand-off waits on the person, so it needs them; any other state that needs them ranks first.
    @Test func aHandoffCountsAsNeedingYouBelowEveryOtherState() {
        var handoff = Fixtures.session("h", in: Self.project)
        handoff.agents[0].outcome = SessionOutcome(state: .handoff, summary: "run /ptr:done", at: Self.now)
        let alone = SidebarModel(projects: [Self.project], sessions: [handoff], now: Self.now).sections[0].rollup
        #expect(alone.needYou == 1 && alone.worst == .handoff)
        var blocked = Fixtures.session("b", in: Self.project)
        blocked.agents[0].outcome = SessionOutcome(state: .blocked, summary: "s", at: Self.now)
        let both = SidebarModel(projects: [Self.project], sessions: [handoff, blocked], now: Self.now).sections[0].rollup
        #expect(both.needYou == 2 && both.worst == .blocked)
    }

    /// `building`/`queued` (#924) and the merge queue's two (#1592) are the UI's: this model never produces them.
    @Test func everyGlyphStateTheModelProducesIsCoveredByTheTable() {
        let drawnByTheUI: Set<SidebarModel.GlyphState> = [.building, .queued, .mergeQueued, .merging]
        let produced = SidebarModel.GlyphState.allCases.filter { !drawnByTheUI.contains($0) }
        #expect(Set(Self.cases.map { "\($0.expected)" }) == Set(produced.map { "\($0)" }))
    }

    /// `Fixtures.session` with its agent used (a conversation), as after a first prompt.
    private static func used(_ name: String, status: SessionStatus = .idle) -> Session {
        var session = Fixtures.session(name, in: project, status: status)
        session.agents[0].conversationID = "c-\(name)"
        return session
    }

    @Test func isAliveNeedsAUsedAgentAndALiveStatus() {
        var noAgent = Fixtures.session("n", in: Self.project)
        noAgent.agents = []
        #expect(!Self.row(noAgent).hasAgent)
        #expect(!Self.row(noAgent).isAlive)
        #expect(Self.row(Self.used("i")).isAlive)
        #expect(Self.row(Fixtures.session("s", in: Self.project, status: .stopped)).isAlive)
        #expect(!Self.row(Self.used("m", status: .missing)).isAlive)
    }

    /// Every session is made with an agent; until its first prompt that agent doesn't make the session alive.
    @Test func aFreshSessionsUnusedAgentDoesNotCount() {
        let fresh = Fixtures.session("f", in: Self.project)
        #expect(!fresh.agents.isEmpty)
        #expect(!Self.row(fresh).hasAgent)
        #expect(!Self.row(fresh).isAlive)

        var cleared = fresh
        cleared.agents[0].previousConversationIDs = ["old"]
        #expect(Self.row(cleared).isAlive)
        var turning = fresh
        turning.agents[0].turn = .running
        #expect(Self.row(turning).isAlive)
        var exited = fresh
        exited.agents[0].lastExit = AgentExit(reason: .crashed, message: nil, at: Self.now)
        #expect(Self.row(exited).isAlive)
        #expect(Self.row(Fixtures.session("r", in: Self.project, status: .running)).isAlive)
        #expect(Self.row(Fixtures.session("w", in: Self.project, status: .waiting)).isAlive)
    }

    @Test func theRowCarriesTheFirstPendingRequestAndItsAgent() {
        var session = Fixtures.session("p", in: Self.project, status: .waiting)
        var second = session.agents[0]
        second.id = AgentID(host: second.id.host, local: "second")
        second.pendingRequest = Self.pending(.question, id: "q")
        var third = second
        third.id = AgentID(host: second.id.host, local: "third")
        third.pendingRequest = Self.pending(.approval, id: "later")
        session.agents += [second, third]
        let row = Self.row(session)
        #expect(row.pending?.requestID == "q")
        #expect(row.pendingAgentID == second.id)
        #expect(row.glyph == .waitingQuestion)
        #expect(Self.row(Fixtures.session("none", in: Self.project)).pending == nil)
        #expect(Self.row(Fixtures.session("none", in: Self.project)).pendingAgentID == nil)
    }

    @Test func firstPendingRequestIsThePlainFirstInAgentOrder() {
        var session = Fixtures.session("f", in: Self.project, status: .waiting)
        #expect(session.firstPendingRequest == nil)
        var second = session.agents[0]
        second.id = AgentID(host: second.id.host, local: "second")
        second.pendingRequest = Self.pending(.question, id: "q")
        var third = second
        third.id = AgentID(host: second.id.host, local: "third")
        third.pendingRequest = Self.pending(.approval, id: "a")
        session.agents += [second, third]
        #expect(session.firstPendingRequest?.agent == second.id)
        #expect(session.firstPendingRequest?.request.requestID == "q")
    }

    @Test func turnStartIsTheEarliestAcrossAgentsAndNilWhenNoneRuns() {
        var session = Fixtures.session("t", in: Self.project, status: .running)
        var other = session.agents[0]
        other.id = AgentID(host: other.id.host, local: "other")
        session.agents[0].turnStartedAt = Date(timeIntervalSince1970: 50)
        other.turnStartedAt = Date(timeIntervalSince1970: 20)
        session.agents.append(other)
        #expect(Self.row(session).turnStartedAt == Date(timeIntervalSince1970: 20))
        #expect(Self.row(Fixtures.session("i", in: Self.project)).turnStartedAt == nil)
    }

    @Test func equalityNoticesPendingGitAndTurnStartOnTheirOwn() {
        let base = Self.used("e")
        let baseRow = Self.row(base)
        #expect(baseRow == Self.row(base))
        var withPending = base
        withPending.agents[0].pendingRequest = Self.pending(.approval)
        var otherPending = base
        otherPending.agents[0].pendingRequest = Self.pending(.approval, id: "r2")
        var withGit = base
        withGit.git = GitSummary(branch: "main", additions: 1)
        var otherGit = base
        otherGit.git = GitSummary(branch: "main", additions: 2)
        var withTurn = base
        withTurn.agents[0].turnStartedAt = Date(timeIntervalSince1970: 5)
        var otherTurn = base
        otherTurn.agents[0].turnStartedAt = Date(timeIntervalSince1970: 6)
        var noAgent = base
        noAgent.agents = []
        #expect(baseRow != Self.row(withPending))
        #expect(Self.row(withPending) != Self.row(otherPending))
        #expect(baseRow != Self.row(withGit))
        #expect(Self.row(withGit) != Self.row(otherGit))
        #expect(baseRow != Self.row(withTurn))
        #expect(Self.row(withTurn) != Self.row(otherTurn))
        #expect(baseRow != Self.row(noAgent))

        // Two agents swapping an identical request differ only in which agent holds it.
        var twoAgents = base
        var second = base.agents[0]
        second.id = AgentID(host: Fixtures.host, local: "second-e")
        twoAgents.agents.append(second)
        var firstHolds = twoAgents
        firstHolds.agents[0].pendingRequest = Self.pending(.approval)
        var secondHolds = twoAgents
        secondHolds.agents[1].pendingRequest = Self.pending(.approval)
        #expect(Self.row(firstHolds) != Self.row(secondHolds))
    }

    @Test func aBareActivityChangeStillLeavesRowsEqual() {
        var later = Fixtures.session("e", in: Self.project)
        later.lastActivityAt = Date(timeIntervalSince1970: 99)
        #expect(Self.row(Fixtures.session("e", in: Self.project)) == Self.row(later))
    }
}
