import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The daemon's `NotificationPolicy` (#177): the client's transitions, moved; output is `HostNotification` (ids only).
@Suite(.timeLimit(.minutes(1))) struct NotificationPolicyTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")

    static func session(
        _ local: String = "s", status: SessionStatus = .idle, unread: Bool = false, exit: AgentExit? = nil,
        limits: [AgentLimit?] = [nil], activity: TimeInterval = 0
    ) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: projectID, name: "main", workspace: .root, status: status,
            agents: limits.enumerated().map { index, limit in
                var agent = Agent(
                    id: AgentID(host: host, local: "a-\(local)-\(index)"), conversationID: nil, previousConversationIDs: [],
                    lastExit: index == 0 ? exit ?? (status == .stopped ? AgentExit(reason: .crashed, message: nil, at: .distantPast) : nil) : nil)
                if index == 0, status == .running || status == .waiting { agent.turn = status == .running ? .running : .waiting }
                agent.activeAt = Date(timeIntervalSince1970: activity)
                agent.limit = limit
                agent.unread = unread
                return agent
            },
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: activity)
        )
    }

    static func map(_ sessions: [Session]) -> [SessionID: Session] {
        Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    }

    static let now = Date(timeIntervalSince1970: 1_000)
    static let future = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(3_600))

    private func notify(_ before: [Session], _ after: [Session], previousAt: Date? = nil) -> [HostNotification] {
        NotificationPolicy.notifications(
            from: Self.map(before), at: previousAt ?? Self.now, to: Self.map(after), now: Self.now, id: { "n" })
    }

    private static func waiting(_ pendings: [PendingRequestSummary?]) -> Session {
        var session = Self.session(status: .waiting)
        session.agents = pendings.enumerated().map { index, pending in
            var agent = Agent(id: AgentID(host: host, local: "w-\(index)"), conversationID: nil, previousConversationIDs: [])
            agent.pendingRequest = pending
            return agent
        }
        return session
    }

    @Test func aSessionThatStartsWaitingNotifiesOnce() {
        let before = [Self.session(status: .running)]
        #expect(notify(before, [Self.session(status: .waiting)]) == [HostNotification(
            id: "n", sessionID: before[0].id, kind: .waiting, agentID: before[0].agents[0].id)])
        // Already waiting before: no repeat.
        #expect(notify([Self.session(status: .waiting)], [Self.session(status: .waiting)]).isEmpty)
    }

    @Test func aWaitOnAnApprovalCarriesTheApproval() throws {
        let pending = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "touch x")
        let result = notify([Self.session(status: .running)], [Self.waiting([pending])])
        try #require(result.count == 1)
        #expect(result[0].kind == .waiting)
        #expect(result[0].approval == HostNotificationApproval(agent: AgentID(host: Self.host, local: "w-0"), request: "r1"))
    }

    @Test func aWaitOnAQuestionCarriesNoApproval() {
        let pending = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: "Which?")
        let result = notify([Self.session(status: .running)], [Self.waiting([pending])])
        #expect(result.map(\.kind) == [.waiting])
        #expect(result[0].approval == nil)
    }

    @Test func aWaitWithNothingPendingCarriesNoApproval() {
        let result = notify([Self.session(status: .running)], [Self.waiting([nil])])
        #expect(result.map(\.kind) == [.waiting])
        #expect(result[0].approval == nil)
    }

    /// The first pending request decides (the one the client's row shows): a question first means no approval.
    @Test func aQuestionFirstMeansNoApprovalEvenWithOneBehindIt() throws {
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let approval = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Edit", detail: "a.swift")
        let result = notify([Self.session(status: .running)], [Self.waiting([question, approval])])
        try #require(result.count == 1)
        #expect(result[0].approval == nil)
    }

    @Test func anApprovalFirstIsTheOneCarried() {
        let first = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Edit", detail: "a.swift")
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let result = notify([Self.session(status: .running)], [Self.waiting([first, question])])
        #expect(result[0].approval == HostNotificationApproval(agent: AgentID(host: Self.host, local: "w-0"), request: "r1"))
    }

    @Test func aDifferentApprovalWhileStillWaitingNotifiesAgain() throws {
        let first = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        let second = PendingRequestSummary(requestID: "r2", kind: .approval, tool: "Edit")
        let result = notify([Self.waiting([first])], [Self.waiting([second])])
        try #require(result.count == 1)
        #expect(result[0].approval?.request == "r2")
        #expect(notify([Self.waiting([first])], [Self.waiting([first])]).isEmpty)
        // A wait that turns into a question posts nothing new.
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        #expect(notify([Self.waiting([first])], [Self.waiting([question])]).isEmpty)
    }

    @Test func aTurnThatFinishesNotifiesWhenUnreadFlipsOn() {
        #expect(notify([Self.session(status: .running)], [Self.session(status: .idle, unread: true)]).map(\.kind) == [.finished])
        // Unread already set, or cleared again: nothing new.
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: false)]).isEmpty)
    }

    /// The daemon holds `unread` back while a turn's background task runs (#747); when it does set it with a task still
    /// running (the hold's time limit passed), that is news.
    @Test func unreadSetWhileATaskStillRunsPostsFinished() {
        var held = Self.session(status: .idle, limits: [nil, nil])
        held.agents[1].runningTasks = 1
        #expect(notify([Self.session(status: .running, limits: [nil, nil])], [held]).isEmpty)
        var released = held
        released.agents[0].unread = true
        #expect(notify([held], [released]).map(\.kind) == [.finished])
    }

    /// A held unread let go as the process crashes: the stop is the news.
    @Test func unreadSetWithAStopPostsStopped() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        #expect(notify([Self.session(status: .idle)], [Self.session(status: .stopped, unread: true, exit: exit)]).map(\.kind) == [.stopped])
    }

    @Test func aStopWithATaskStillRunningStillNotifies() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        var stopped = Self.session(status: .stopped, unread: true, exit: exit)
        stopped.agents[0].runningTasks = 1
        #expect(notify([Self.session(status: .running)], [stopped]).map(\.kind) == [.stopped])
    }

    @Test func aStopNotifies() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        let result = notify([Self.session(status: .running)], [Self.session(status: .stopped, exit: exit)])
        #expect(result.map(\.kind) == [.stopped])
        #expect(result[0].approval == nil && result[0].limitKind == nil && result[0].resetsAt == nil)
    }

    @Test func newArchivedAndUnknownSessionsAreIgnored() {
        #expect(notify([Self.session("a")], [Self.session("a"), Self.session("b", status: .waiting)]).isEmpty) // appeared now: baseline
        #expect(notify([Self.session(status: .running)], [Self.session(status: .archived, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .running)], []).isEmpty)
    }

    @Test func severalNotificationsComeBackInAStableOrder() {
        let before = [Self.session("b", status: .running), Self.session("a", status: .running)]
        let after = [Self.session("b", status: .waiting), Self.session("a", status: .waiting)]
        #expect(notify(before, after).map(\.sessionID.local) == ["a", "b"])
    }

    @Test func eachNotificationGetsItsOwnID() {
        var next = 0
        let before = [Self.session("b", status: .running), Self.session("a", status: .running)]
        let after = [Self.session("b", status: .waiting), Self.session("a", status: .waiting)]
        let result = NotificationPolicy.notifications(from: Self.map(before), at: Self.now, to: Self.map(after), now: Self.now, id: {
            next += 1
            return "n\(next)"
        })
        #expect(Set(result.map(\.id)) == ["n1", "n2"])
    }

    @Test func aNewActiveLimitNotifiesOnceWithItsKindAndResetTime() {
        let before = [Self.session()]
        #expect(notify(before, [Self.session(limits: [Self.future])]) == [HostNotification(
            id: "n", sessionID: before[0].id, kind: .limitReached, limitKind: .session, resetsAt: Self.future.resetsAt,
            agentID: before[0].agents[0].id)])
        #expect(notify([Self.session(limits: [Self.future])], [Self.session(limits: [Self.future])]).isEmpty)
    }

    @Test func aLimitWithoutAResetTimeIsActiveAndNotifies() {
        #expect(notify([Self.session()], [Self.session(limits: [AgentLimit(kind: .weekly)])]).map(\.kind) == [.limitReached])
    }

    @Test func aLimitAlreadyPastItsResetDoesNotNotify() {
        let past = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-1))
        #expect(notify([Self.session()], [Self.session(limits: [past])]).isEmpty)
    }

    @Test func aDifferentKindWhileLimitedDoesNotNotifyAgain() {
        let weekly = AgentLimit(kind: .weekly, resetsAt: Self.now.addingTimeInterval(9_000))
        #expect(notify([Self.session(limits: [Self.future])], [Self.session(limits: [weekly])]).isEmpty)
    }

    @Test func anyAgentOfTheSessionCanCarryTheLimit() {
        #expect(notify([Self.session(limits: [nil, nil])], [Self.session(limits: [nil, Self.future])]).map(\.kind) == [.limitReached])
        #expect(notify([Self.session(limits: [nil, Self.future])], [Self.session(limits: [nil, nil])]).map(\.kind) == [.limitReset])
    }

    @Test func aLimitThatClearsWithoutATurnNotifiesTheResetWithTheClearedKind() {
        let result = notify([Self.session(limits: [Self.future])], [Self.session()])
        #expect(result.map(\.kind) == [.limitReset])
        #expect(result.first?.limitKind == .session)
        #expect(result.first?.resetsAt == nil)
    }

    @Test func aLimitThatTheTimerClearedAfterItsResetTimeStillNotifiesTheReset() {
        // In force when the previous state was recorded, past its reset by the time the clear arrives.
        let expired = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-5))
        let previousAt = Self.now.addingTimeInterval(-60)
        #expect(notify([Self.session(limits: [expired])], [Self.session()], previousAt: previousAt).map(\.kind) == [.limitReset])
    }

    @Test func aLimitNeverInForceWhenRecordedIsNoReachedAndNoReset() {
        // Already past its reset when the previous state was recorded: `limitReached` never announced it.
        let skewed = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-30))
        let previousAt = Self.now.addingTimeInterval(-10)
        #expect(notify([Self.session()], [Self.session(limits: [skewed])], previousAt: previousAt).isEmpty)
        #expect(notify([Self.session(limits: [skewed])], [Self.session()], previousAt: previousAt).isEmpty)
    }

    @Test func aTurnThatEndsAfterItsLimitArrivedNotifiesTheLimitOnlyOnce() {
        let first = Self.session(status: .running)
        let limited = Self.session(status: .running, limits: [Self.future])
        let ended = Self.session(status: .idle, unread: true, limits: [Self.future])
        #expect(notify([first], [limited]).map(\.kind) == [.limitReached])
        #expect(notify([limited], [ended]).isEmpty)
        // A turn that ends with no limit in force still finishes.
        let past = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-1))
        #expect(notify([Self.session(status: .running)], [Self.session(unread: true, limits: [past])]).map(\.kind) == [.finished])
    }

    @Test func aLimitClearedByANewTurnDoesNotNotifyTheReset() {
        for status in [SessionStatus.running, .waiting, .creating] {
            #expect(notify([Self.session(limits: [Self.future])], [Self.session(status: status)]).filter { $0.kind == .limitReset }.isEmpty)
        }
    }

    @Test func aTurnThatEndsOnALimitNotifiesTheLimitNotFinished() {
        #expect(notify([Self.session(status: .running)], [Self.session(unread: true, limits: [Self.future])]).map(\.kind) == [.limitReached])
    }

    @Test func aTurnThatRanAndEndedBetweenUpsertsIsNotAReset() {
        let before = Self.session(unread: true, limits: [Self.future], activity: 10)
        let after = Self.session(unread: true, activity: 20)
        #expect(notify([before], [after]).isEmpty)
        // The timer clearing it leaves lastActivityAt alone: still a reset.
        #expect(notify([before], [Self.session(unread: true, activity: 10)]).map(\.kind) == [.limitReset])
    }

    @Test func aLimitCarryingAgentThatIsGoneIsNotAReset() {
        var gone = Self.session()
        gone.agents = []
        #expect(notify([Self.session(limits: [Self.future])], [gone]).isEmpty)
        // Another agent without a limit doesn't stand in for the one that carried it.
        #expect(notify([Self.session(limits: [nil, Self.future])], [Self.session(limits: [nil])]).isEmpty)
    }

    // MARK: Several agents (ADR 0056)

    private static func pair(_ edit: (inout [Agent]) -> Void = { _ in }, status: SessionStatus = .idle) -> Session {
        var session = Self.session(status: status, limits: [nil, nil])
        edit(&session.agents)
        return session
    }

    private func agents(_ notes: [HostNotification]) -> [String] { notes.map { $0.agentID?.local ?? "-" } }

    @Test func aSecondAgentThatFinishesWhileTheFirstIsUnreadIsNews() {
        let before = Self.pair({ $0[0].unread = true })
        var after = before
        after.agents[1].unread = true
        let notes = notify([before], [after])
        #expect(notes.map(\.kind) == [.finished] && agents(notes) == ["a-s-1"])
    }

    @Test func eachAgentPostsItsOwnReport() {
        let at = Date(timeIntervalSince1970: 5)
        let before = Self.pair({
            $0[0].unread = true
            $0[0].outcome = SessionOutcome(state: .blocked, summary: "needs the key", at: at)
        })
        var after = before
        after.agents[1].unread = true
        after.agents[1].outcome = SessionOutcome(state: .done, summary: "reviewed", at: at)
        let notes = notify([before], [after])
        #expect(notes.map(\.kind) == [.reportedDone] && notes.map(\.body) == ["reviewed"] && agents(notes) == ["a-s-1"])
    }

    @Test func twoAgentsInOneChangeBothPost() {
        let after = Self.pair({
            $0[0].unread = true
            $0[0].lastExit = nil
            $0[1].lastExit = AgentExit(reason: .crashed, message: nil, at: .distantPast)
        }, status: .stopped)
        let notes = notify([Self.pair(status: .running)], [after])
        #expect(notes.map(\.kind) == [.finished, .stopped] && agents(notes) == ["a-s-0", "a-s-1"])
    }

    @Test func anAgentThatCrashesWhileAnotherRunsIsNews() {
        let before = Self.pair(status: .running)
        var after = before
        after.agents[1].lastExit = AgentExit(reason: .crashed, message: nil, at: .distantPast)
        #expect(agents(notify([before], [after])) == ["a-s-1"])
        #expect(notify([after], [after]).isEmpty)
    }

    /// The current request moves to another agent's, also when that is a question: the row now shows that one.
    @Test func aWaitThatPassesToAnotherAgentIsNews() {
        let approval = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let notes = notify([Self.waiting([approval, question])], [Self.waiting([nil, question])])
        #expect(notes.map(\.kind) == [.waiting] && agents(notes) == ["w-1"] && notes[0].approval == nil)
        #expect(notify([Self.waiting([approval, nil])], [Self.waiting([approval, question])]).isEmpty, "the first is still the current one")
    }

    @Test func agentsOnOneAccountPostItsLimitOnce() {
        let one = Self.pair({ $0[0].limit = Self.future })
        let both = Self.pair({ $0[0].limit = Self.future; $0[1].limit = Self.future })
        #expect(agents(notify([Self.pair()], [both])) == ["a-s-0"])
        #expect(notify([one], [both]).isEmpty)
        #expect(notify([both], [one]).isEmpty, "one of them still shows it")
        #expect(notify([one], [Self.pair()]).map(\.kind) == [.limitReset])
        #expect(notify([both], [Self.pair()]).map(\.kind) == [.limitReset])
    }

    @Test func aLongerLimitOfTheSameAccountIsNews() {
        let before = Self.pair({ $0[0].limit = Self.future })
        var after = before
        after.agents[1].limit = AgentLimit(kind: .weekly, resetsAt: Self.now.addingTimeInterval(86_400))
        let notes = notify([before], [after])
        #expect(notes.map(\.limitKind) == [.weekly] && agents(notes) == ["a-s-1"])
    }

    @Test func anotherAccountsLimitIsItsOwnNews() {
        var one = Self.pair({ $0[0].limit = Self.future })
        one.agents[1].accountID = "work"
        var both = one
        both.agents[1].limit = Self.future
        let notes = notify([one], [both])
        #expect(notes.map(\.kind) == [.limitReached] && agents(notes) == ["a-s-1"])
    }

    /// Another agent's turn says nothing about this one's limit.
    @Test func aResetIsNewsWhileAnotherAgentRuns() {
        var before = Self.pair({ $0[0].limit = Self.future }, status: .running)
        (before.agents[0].turn, before.agents[1].turn) = (nil, .running)
        var after = before
        after.agents[0].limit = nil
        after.lastActivityAt = Date(timeIntervalSince1970: 50)
        #expect(notify([before], [after]).map(\.kind) == [.limitReset])
    }

    @Test func anAgentAddedSinceStartsFromNothing() {
        let before = Self.session(limits: [nil])
        #expect(notify([before], [Self.pair()]).isEmpty)
        #expect(agents(notify([before], [Self.pair({ $0[1].unread = true })])) == ["a-s-1"])
    }
}
