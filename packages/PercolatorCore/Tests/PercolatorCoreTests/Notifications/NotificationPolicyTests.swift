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
                    lastExit: index == 0 ? exit : nil)
                agent.limit = limit
                return agent
            },
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: activity), unread: unread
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
        #expect(notify(before, [Self.session(status: .waiting)]) == [HostNotification(id: "n", sessionID: before[0].id, kind: .waiting)])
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

    /// A turn that ends with a background task still running (a build the agent waits on) is not the end of the work: the
    /// turn that task's end wakes posts `finished`.
    @Test func aTurnThatEndsWithATaskStillRunningPostsNoFinished() {
        var waiting = Self.session(status: .idle, unread: true, limits: [nil, nil])
        waiting.agents[1].runningTasks = 1
        #expect(notify([Self.session(status: .running, limits: [nil, nil])], [waiting]).isEmpty)
        // The task ends (count gone, nothing else changed): still nothing, the woken turn is about to start.
        #expect(notify([waiting], [Self.session(status: .idle, unread: true, limits: [nil, nil])]).isEmpty)
        // The woken turn: started (unread cleared), then ended with nothing left running.
        let woken = Self.session(status: .running, limits: [nil, nil])
        #expect(notify([waiting], [woken]).isEmpty)
        #expect(notify([woken], [Self.session(status: .idle, unread: true, limits: [nil, nil])]).map(\.kind) == [.finished])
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
            id: "n", sessionID: before[0].id, kind: .limitReached, limitKind: .session, resetsAt: Self.future.resetsAt)])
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
}
