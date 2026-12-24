import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #698: a turn that ends with the agent's reported outcome posts that outcome's notification INSTEAD of `finished`.
@Suite(.timeLimit(.minutes(1))) struct NotificationPolicyReportTests {
    private static let at = Date(timeIntervalSince1970: 5)

    private func session(_ status: SessionStatus = .idle, unread: Bool = false, outcome: SessionOutcome? = nil) -> Session {
        var session = NotificationPolicyTests.session(status: status, unread: unread)
        session.agents[0].outcome = outcome
        return session
    }

    private func notify(_ before: Session, _ after: Session) -> [HostNotification] {
        NotificationPolicy.notifications(
            from: NotificationPolicyTests.map([before]), at: NotificationPolicyTests.now, to: NotificationPolicyTests.map([after]),
            now: NotificationPolicyTests.now, id: { "n" })
    }

    private func outcome(_ state: SessionOutcomeState, _ summary: String = "the summary") -> SessionOutcome {
        SessionOutcome(state: state, summary: summary, at: Self.at)
    }

    @Test(arguments: [
        (SessionOutcomeState.done, NotificationKind.reportedDone), (.blocked, .reportedBlocked), (.failed, .reportedFailed),
        (.handoff, .reportedHandoff),
    ])
    func aTurnEndingWithAReportPostsItsKindInsteadOfFinished(state: SessionOutcomeState, kind: NotificationKind) {
        let result = notify(session(.running), session(unread: true, outcome: outcome(state, "tests red")))
        #expect(result == [HostNotification(id: "n", sessionID: result[0].sessionID, kind: kind, body: "tests red", agentID: result[0].agentID)])
    }

    @Test func aTurnEndingWithoutAReportStillPostsFinished() {
        #expect(notify(session(.running), session(unread: true)).map(\.kind) == [.finished])
    }

    @Test func aReportAloneNeverRepeatsOnLaterChanges() {
        let reported = session(unread: true, outcome: outcome(.done))
        #expect(notify(reported, reported).isEmpty)
        var seen = reported
        seen.agents[0].unread = false
        #expect(notify(reported, seen).isEmpty)
    }

    @Test func aReportMadeMidTurnPostsNothingUntilTheTurnEnds() {
        #expect(notify(session(.running), session(.running, outcome: outcome(.done))).isEmpty)
    }

    @Test func aWaitOrStopStillWinsOverTheReport() {
        #expect(notify(session(.running), session(.waiting, outcome: outcome(.done))).map(\.kind) == [.waiting])
        #expect(notify(session(.running), session(.stopped, unread: true, outcome: outcome(.failed))).map(\.kind) == [.stopped])
    }

    @Test func aHeldUnreadLetGoPostsTheReport() {
        // #747: unread is held while a task runs; the report stands until the hold is released.
        let held = session(outcome: outcome(.done))
        #expect(notify(held, session(unread: true, outcome: outcome(.done))).map(\.kind) == [.reportedDone])
    }
}
