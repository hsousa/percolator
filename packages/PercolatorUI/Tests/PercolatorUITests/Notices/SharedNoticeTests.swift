import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SharedNoticeTests {
    private static let remote = HostRef.remote("studio")

    @Test func anExitedShellStaysAndARestoredOneIsRead() {
        let exited = TerminalNoticeCard.exited, restored = TerminalNoticeCard.restored(occurrence: "1")
        #expect(!exited.isEvent && exited.actions.map(\.id) == ["terminal-restart"] && exited.titleID == "terminal-exited")
        #expect(restored.leavesByItself && restored.dismissID == "terminal-restored-dismiss")
        #expect(NoticeArrangement([restored, exited], settled: []).top == exited)
    }

    @Test func aClearedSiteIsReadAndAFailureWaitsForThePerson() {
        let cleared = BrowserSiteClearModel.Notice.cleared(site: "a.com").card
        #expect(cleared.leavesByItself && cleared.titleID == "browser-clear-cleared")
        let failed = BrowserSiteClearModel.Notice.failed("No").card
        #expect(failed.isEvent && !failed.leavesByItself && failed.severity == .error && failed.titleID == "browser-clear-error")
    }

    @Test func onlyAnIDConflictIsAHostNotice() {
        let conflict = HostStateModel.hostIDConflict(name: "Studio").conflictNotice(host: Self.remote, device: "Mac")
        #expect(conflict?.kind == .hostIDConflict && conflict?.host == Self.remote && conflict?.severity == .warning)
        #expect(HostStateModel.none.conflictNotice(host: Self.remote, device: "Mac") == nil)
        #expect(HostStateModel.offline(attempt: 2, name: "Studio").conflictNotice(host: Self.remote, device: "Mac") == nil)
    }

    @Test func aDatabaseProblemIsAnErrorOfItsHost() {
        let notice = DatabaseProblemPresentation(DatabaseProblem(reason: .newerSchema), hostName: "Studio").notice(host: Self.remote)
        #expect(notice.severity == .error && notice.host == Self.remote && notice.title == "Update Percolator to See Projects")
        #expect(notice.details.first?.text.contains("Studio") == true)
    }

    @Test func unreviewedCommandsOfferTheReviewAndCantBeDismissed() {
        let notice = TrustReviewText.notice(TrustFileBodyTests.status(.untrusted, commands: 1), host: .local)
        #expect(notice.severity == .warning && !notice.isEvent && notice.actions.map(\.id) == ["trust-review-button"])
    }

    @Test func aScreenRunIsAnEventThatWaitsForItsSetUp() {
        let notice = VMScreenRunNotice.notice(host: .local)
        #expect(notice.isEvent && !notice.leavesByItself && notice.dismissID == "vm-screen-run-dismiss")
        #expect(notice.actions.map(\.id) == ["vm-screen-run-set-up"])
    }
}
