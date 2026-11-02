import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct NotificationPolicyTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)

    static func session(
        _ local: String = "s", name: String = "main", status: SessionStatus = .idle, unread: Bool = false, exit: AgentExit? = nil,
        limits: [AgentLimit?] = [nil], activity: TimeInterval = 0
    ) -> Session {
        Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: name, workspace: .root, status: status,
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

    private func notify(
        _ before: [Session]?, _ after: [Session], viewing: Set<SessionID> = [], previousAt: Date? = nil
    ) -> [SessionNotification] {
        NotificationPolicy.notifications(
            from: before.map(Self.map), at: previousAt, to: Self.map(after), projects: [Self.project], viewing: viewing, now: Self.now)
    }

    @Test func theFirstSnapshotNotifiesNothing() {
        #expect(notify(nil, [Self.session(status: .waiting)]).isEmpty)
    }

    @Test func aSessionThatStartsWaitingNotifiesOnce() {
        let before = [Self.session(status: .running)]
        let result = notify(before, [Self.session(status: .waiting)])
        #expect(result == [SessionNotification(sessionID: before[0].id, kind: .waiting, sessionName: "main", projectName: "demo", detail: nil)])
        // Already waiting before: no repeat.
        #expect(notify([Self.session(status: .waiting)], [Self.session(status: .waiting)]).isEmpty)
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

    @Test func aWaitOnAnApprovalCarriesTheRequestAndNamesTheTool() {
        let pending = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "touch x")
        let result = notify([Self.session(status: .running)], [Self.waiting([pending])])
        #expect(result.count == 1)
        #expect(result[0].kind == .waiting)
        #expect(result[0].approval == ApprovalRef(agent: AgentID(host: Self.host, local: "w-0"), request: "r1"))
        #expect(result[0].tool == "Bash")
        #expect(result[0].detail == "touch x")
    }

    @Test func aWaitOnAQuestionCarriesNoApproval() {
        let pending = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion", detail: "Which?")
        let result = notify([Self.session(status: .running)], [Self.waiting([pending])])
        #expect(result.count == 1)
        #expect(result[0].approval == nil)
        #expect(result[0].tool == nil)
        #expect(result[0].detail == nil)
    }

    @Test func aWaitWithNothingPendingCarriesNoApproval() {
        let result = notify([Self.session(status: .running)], [Self.waiting([nil])])
        #expect(result.count == 1)
        #expect(result[0].approval == nil)
    }

    /// The notification follows the session's first pending request (what its sidebar row shows): a question first
    /// means no actions, even with an approval behind it.
    @Test func aQuestionFirstMeansNoApprovalEvenWithOneBehindIt() {
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let approval = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Edit", detail: "a.swift")
        let session = Self.waiting([question, approval])
        let result = notify([Self.session(status: .running)], [session])
        #expect(result.count == 1)
        #expect(result[0].approval == nil)
        #expect(result[0].tool == nil)
        #expect(NotificationPolicy.approvalRequestID(in: session) == nil)
        let row = SidebarModel(projects: [Self.project], sessions: [session]).sections[0].rows[0]
        #expect(row.glyph == .waitingQuestion)
        #expect(row.pending?.requestID == "q1")
    }

    @Test func anApprovalFirstIsTheOneTheNotificationAndTheRowAgreeOn() {
        let first = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Edit", detail: "a.swift")
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let session = Self.waiting([first, question])
        let result = notify([Self.session(status: .running)], [session])
        #expect(result[0].approval == ApprovalRef(agent: AgentID(host: Self.host, local: "w-0"), request: "r1"))
        #expect(result[0].tool == "Edit")
        let row = SidebarModel(projects: [Self.project], sessions: [session]).sections[0].rows[0]
        #expect(row.glyph == .waitingApproval)
        #expect(row.pending?.requestID == "r1")
        #expect(row.pendingAgentID == AgentID(host: Self.host, local: "w-0"))
    }

    @Test func aDifferentApprovalWhileStillWaitingNotifiesAgain() {
        let first = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        let second = PendingRequestSummary(requestID: "r2", kind: .approval, tool: "Edit")
        let result = notify([Self.waiting([first])], [Self.waiting([second])])
        #expect(result.count == 1)
        #expect(result[0].approval?.request == "r2")
        #expect(notify([Self.waiting([first])], [Self.waiting([first])]).isEmpty)
        // A wait that turns into a question posts nothing new.
        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        #expect(notify([Self.waiting([first])], [Self.waiting([question])]).isEmpty)
    }

    @Test func theProjectsHomeIsNamedHome() {
        let home = Self.session(name: "demo", status: .running)
        var project = Self.project
        project.homeSessionID = home.id
        var after = home
        after.status = .waiting
        let result = NotificationPolicy.notifications(
            from: Self.map([home]), to: Self.map([after]), projects: [project], viewing: [], now: Self.now)
        #expect(result.map(\.sessionName) == ["Home"])
        #expect(result.map(\.projectName) == ["demo"])
    }

    @Test func aTurnThatFinishesNotifiesWhenUnreadFlipsOn() {
        let result = notify([Self.session(status: .running)], [Self.session(status: .idle, unread: true)])
        #expect(result.map(\.kind) == [.finished])
        // Unread already set, or cleared again: nothing new.
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .idle, unread: true)], [Self.session(status: .idle, unread: false)]).isEmpty)
    }

    @Test func aStopCarriesTheExitMessage() {
        let exit = AgentExit(reason: .crashed, message: "Claude exited with status 2", at: Date(timeIntervalSince1970: 0))
        let result = notify([Self.session(status: .running)], [Self.session(status: .stopped, exit: exit)])
        #expect(result.map(\.kind) == [.stopped])
        #expect(result.first?.detail == "Claude exited with status 2")
    }

    @Test func aSessionTheWindowIsShowingIsNeverNotified() {
        let before = [Self.session(status: .running)]
        let viewing: Set<SessionID> = [before[0].id]
        #expect(notify(before, [Self.session(status: .waiting)], viewing: viewing).isEmpty)
        #expect(notify(before, [Self.session(status: .idle, unread: true)], viewing: viewing).isEmpty)
    }

    @Test func newArchivedAndUnknownSessionsAreIgnored() {
        #expect(notify([Self.session("a")], [Self.session("a"), Self.session("b", status: .waiting)]).isEmpty) // appeared this snapshot
        #expect(notify([Self.session(status: .running)], [Self.session(status: .archived, unread: true)]).isEmpty)
        #expect(notify([Self.session(status: .running)], []).isEmpty)
    }

    @Test func severalNotificationsComeBackInAStableOrder() {
        let before = [Self.session("b", name: "beta", status: .running), Self.session("a", name: "alpha", status: .running)]
        let after = [Self.session("b", name: "beta", status: .waiting), Self.session("a", name: "alpha", status: .waiting)]
        #expect(notify(before, after).map(\.sessionName) == ["alpha", "beta"])
    }

    @Test func aNewActiveLimitNotifiesOnceWithItsResetTime() {
        let before = [Self.session()]
        let result = notify(before, [Self.session(limits: [Self.future])])
        #expect(result == [SessionNotification(
            sessionID: before[0].id, kind: .limitReached, sessionName: "main", projectName: "demo", detail: nil,
            resetsAt: Self.future.resetsAt, limitKind: .session)])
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

    @Test func aLimitThatClearsWithoutATurnNotifiesTheReset() {
        let result = notify([Self.session(limits: [Self.future])], [Self.session()])
        #expect(result.map(\.kind) == [.limitReset])
        #expect(result.first?.resetsAt == nil)
    }

    @Test func aLimitThatTheTimerClearedAfterItsResetTimeStillNotifiesTheReset() {
        // In force when the previous snapshot was taken, past its reset by the time the clear arrives.
        let expired = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-5))
        let previousAt = Self.now.addingTimeInterval(-60)
        #expect(notify([Self.session(limits: [expired])], [Self.session()], previousAt: previousAt).map(\.kind) == [.limitReset])
    }

    @Test func aClientClockAheadOfTheDaemonNeverPostsAResetWithoutAReached() {
        // The daemon's limit is already past its reset on this clock: `limitReached` never announced it.
        let skewed = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-30))
        let previousAt = Self.now.addingTimeInterval(-10)
        #expect(notify([Self.session()], [Self.session(limits: [skewed])], previousAt: previousAt).isEmpty)
        #expect(notify([Self.session(limits: [skewed])], [Self.session()], previousAt: previousAt).isEmpty)
    }

    @Test func aTurnThatEndsAfterItsLimitArrivedNotifiesTheLimitOnlyOnce() {
        // The daemon stores the limit while the turn still runs, then ends the turn (unread) in a later snapshot.
        let first = Self.session(status: .running)
        let limited = Self.session(status: .running, limits: [Self.future])
        let ended = Self.session(status: .idle, unread: true, limits: [Self.future])
        let reached = notify([first], [limited])
        let afterEnd = notify([limited], [ended])
        #expect(reached.map(\.kind) == [.limitReached])
        #expect(afterEnd.isEmpty)
        // A turn that ends with no limit in force still finishes.
        let past = AgentLimit(kind: .session, resetsAt: Self.now.addingTimeInterval(-1))
        #expect(notify([Self.session(status: .running)], [Self.session(unread: true, limits: [past])]).map(\.kind) == [.finished])
    }

    @Test func aLimitClearedByANewTurnDoesNotNotifyTheReset() {
        for status in [SessionStatus.running, .waiting, .creating] {
            #expect(notify([Self.session(limits: [Self.future])], [Self.session(status: status)]).filter { $0.kind == .limitReset }.isEmpty)
        }
    }

    @Test func aViewedSessionNeverNotifiesALimit() {
        let before = [Self.session()]
        let viewing: Set<SessionID> = [before[0].id]
        #expect(notify(before, [Self.session(limits: [Self.future])], viewing: viewing).isEmpty)
        #expect(notify([Self.session(limits: [Self.future])], [Self.session()], viewing: viewing).isEmpty)
    }

    @Test func aTurnThatEndsOnALimitNotifiesTheLimitNotFinished() {
        let result = notify([Self.session(status: .running)], [Self.session(unread: true, limits: [Self.future])])
        #expect(result.map(\.kind) == [.limitReached])
    }

    @Test func aTurnThatRanAndEndedBetweenSnapshotsIsNotAReset() {
        // Limited and already unread; a new turn cleared both, ended fast (unread again), and only the end is seen.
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
