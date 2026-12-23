import PercolatorClient
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct NoticeArrangementTests {
    private static let remote = HostRef.remote("studio")

    private func notice(_ kind: NoticeKind, _ severity: Notice.Severity, host: HostRef? = .local, progress: Bool = false) -> Notice {
        Notice(kind, severity, host: host, title: kind.rawValue, showsProgress: progress)
    }

    private func kinds(_ notices: [Notice], settled: Set<NoticeKind> = []) -> [NoticeKind] {
        NoticeArrangement(notices, settled: settled).notices.map(\.kind)
    }

    @Test func severityWinsOverLevel() {
        #expect(kinds([notice(.vmScreenRun, .info), notice(.trust, .warning), notice(.databaseProblem, .error)])
            == [.databaseProblem, .trust, .vmScreenRun])
    }

    @Test func theWiderLevelWinsBetweenEqualSeverities() {
        #expect(kinds([notice(.trust, .warning), notice(.hostIDConflict, .warning), notice(.personUnverified, .warning)])
            == [.personUnverified, .hostIDConflict, .trust])
    }

    @Test func theDeclaredOrderBreaksTheLastTie() {
        #expect(kinds([notice(.vmScreenRun, .info), notice(.daemonRestart, .info)]) == [.daemonRestart, .vmScreenRun])
        // What stops the next message first.
        #expect(kinds([notice(.limit, .warning), notice(.modelProblem, .error), notice(.startError, .error), notice(.providerUnavailable, .error)])
            == [.providerUnavailable, .startError, .modelProblem, .limit])
    }

    @Test func theTopOneShowsAndTheRestWaitBehindIt() {
        let arrangement = NoticeArrangement([notice(.vmScreenRun, .info), notice(.trust, .warning), notice(.daemonRestart, .info)], settled: [])
        #expect(arrangement.top?.kind == .trust && arrangement.moreCount == 2)
        #expect(arrangement.drawn(expanded: false).map(\.kind) == [.trust])
        #expect(arrangement.drawn(expanded: true).count == 3)
        let none = NoticeArrangement([], settled: [])
        #expect(none.top == nil && none.moreCount == 0 && none.drawn(expanded: true).isEmpty)
    }

    @Test func anUnreachableHostHidesItsOwnNoticesOnly() {
        let arrangement = NoticeArrangement(
            [notice(.trust, .error), notice(.vmScreenRun, .info), notice(.connection, .warning), notice(.hostIDConflict, .warning, host: Self.remote)],
            settled: [])
        #expect(arrangement.notices.map(\.kind) == [.connection, .hostIDConflict])
        #expect(arrangement.unreachableHosts == [.local])
    }

    /// A drop too short to show its notice hides nothing either: the others would flicker.
    @Test func progressShowsAndHidesOthersOnlyOnceSettled() {
        let all = [notice(.connection, .info, progress: true), notice(.trust, .warning)]
        let early = NoticeArrangement(all, settled: [.trust])
        #expect(early.notices.map(\.kind) == [.trust] && early.unreachableHosts.isEmpty)
        let late = NoticeArrangement(all, settled: [.trust, .connection])
        #expect(late.notices.map(\.kind) == [.connection] && late.unreachableHosts == [.local])
    }

    @Test func onlyInformationWithNothingToDoLeavesByItself() {
        let act = Notice.Action(id: "a", title: "A")
        #expect(Notice(.terminalRestored, .info, title: "t", isEvent: true).leavesByItself)
        #expect(!Notice(.vmScreenRun, .info, title: "t", actions: [act], isEvent: true).leavesByItself)
        #expect(!Notice(.browserSiteData, .error, title: "t", isEvent: true).leavesByItself)
        #expect(!Notice(.daemonRestart, .info, title: "t").leavesByItself)
    }

    @Test func everyKindHasItsOwnID() {
        #expect(Set(NoticeKind.allCases.map(\.rawValue)).count == NoticeKind.allCases.count)
    }
}
