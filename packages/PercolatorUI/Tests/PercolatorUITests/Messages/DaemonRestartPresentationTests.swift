import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The pending restart's notice and popover (#1248, #1513), and the iOS notice while a drain holds new work.
@Suite(.timeLimit(.minutes(1))) struct DaemonRestartPresentationTests {
    static let host = HostID(rawValue: "h")
    static let known = SessionID(host: host, local: "s1")
    static let other = SessionID(host: host, local: "s2")
    static let agent = AgentID(host: host, local: "a1")
    static let sessions = [
        known: Session(
            id: known, projectID: ProjectID(host: host, local: "p"), name: "fix-login", workspace: .root, status: .running, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        ),
    ]

    private func present(_ drain: DaemonDrain?, pending: Bool = false, holds: Bool = true) -> DaemonRestartPresentation? {
        DaemonRestartPresentation(drain: drain, olderDaemonUpdatePending: pending, olderDaemonDrainHolds: holds, sessions: Self.sessions)
    }

    @Test func nothingPendingShowsNothing() {
        #expect(present(nil) == nil)
    }

    @Test func aWaitingDrainCountsBusySessionsAndListsOneRowPerSession() throws {
        let drain = DaemonDrain(action: .restart, blockers: [
            DrainBlocker(kind: .turn, sessionID: Self.known, agentID: Self.agent),
            DrainBlocker(kind: .task, sessionID: Self.known, agentID: Self.agent, title: "npm run dev"),
            DrainBlocker(kind: .task, sessionID: Self.other, title: "swift test"),
        ], holdsNewWork: false)
        let p = try #require(present(drain))
        #expect(!p.showsSpinner)
        #expect(p.summary == "Restarting the daemon once agents are idle: waiting for 1 turn and 2 background tasks.")
        #expect(p.rows == [
            .init(sessionID: Self.known, name: "fix-login", detail: "working, npm run dev", stopAgent: Self.agent),
            .init(sessionID: Self.other, name: "A session", detail: "swift test", stopAgent: nil),
        ])
        #expect(p.hold == .init(isOn: false))
        #expect(p.actions == [.cancel, .stopNow(title: "Restart Now")])
        #expect(p.note == nil)
    }

    @Test func blockersCutByTheDaemonCountAsBusyAndAsMore() throws {
        let drain = DaemonDrain(action: .quit, blockers: [DrainBlocker(kind: .turn, sessionID: Self.known)], blockerCount: 3, holdsNewWork: true)
        let p = try #require(present(drain))
        #expect(p.moreCount == 2)
        #expect(p.hold == .init(isOn: true))
        #expect(p.actions == [.cancel, .stopNow(title: "Quit Now")])
    }

    @Test func anIdleDrainIsAboutToStopWithASpinnerAndNoActions() throws {
        let p = try #require(present(DaemonDrain(action: .restart, blockers: [], holdsNewWork: false)))
        #expect(p.showsSpinner)
        #expect(p.rows.isEmpty)
        #expect(p.hold == nil)
        #expect(p.actions.isEmpty)
        #expect(present(DaemonDrain(action: .quit, blockers: []))?.summary == "Quitting the daemon…")
    }

    @Test func anOlderDaemonsDrainCantBeReleasedAndSaysItHolds() throws {
        let drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.known)])
        let p = try #require(present(drain))
        #expect(p.hold == nil)
        #expect(p.note == "This daemon holds new prompts until it restarts.")
        #expect(p.actions == [.cancel, .stopNow(title: "Restart Now")])
    }

    @Test func anOlderDaemonsUpdateOffersTheRestart() throws {
        let p = try #require(present(nil, pending: true))
        #expect(!p.showsSpinner)
        #expect(p.summary == "The daemon runs an older version of Percolator. Restart it to update.")
        #expect(p.note == "Restarting when idle holds new prompts until the daemon restarts.")
        #expect(p.actions == [.restartWhenIdle, .stopNow(title: "Restart Now")])
        // A daemon that drains without holding needs no warning.
        #expect(present(nil, pending: true, holds: false)?.note == nil)
        // A drain under way wins over the pending update.
        #expect(present(DaemonDrain(action: .restart, blockers: []), pending: true)?.summary == "Restarting the daemon…")
    }

    @Test func aStaleDaemonSaysItRunsFromARemovedCopy() throws {
        let p = try #require(DaemonRestartPresentation(
            drain: nil, olderDaemonUpdatePending: true, olderDaemonDrainHolds: false, staleExecutable: true, sessions: Self.sessions))
        #expect(p.summary == "The daemon runs from a copy of Percolator that is no longer installed. Restart it to finish the update.")
        #expect(p.actions == [.restartWhenIdle, .stopNow(title: "Restart Now")])
    }

    /// #1611: the automatic restart waits for idle at once, so its notice has to say what is wrong meanwhile.
    @Test func aStaleDaemonsWaitingRestartSaysWhatIsWrong() throws {
        func present(_ blockers: [DrainBlocker], holds: Bool?) throws -> DaemonRestartPresentation {
            try #require(DaemonRestartPresentation(
                drain: DaemonDrain(action: .restart, blockers: blockers, holdsNewWork: holds), olderDaemonUpdatePending: false,
                staleExecutable: true, sessions: Self.sessions))
        }
        let stale = "The daemon runs from a copy of Percolator that is no longer installed. The browser may not work until it restarts."
        let turn = DrainBlocker(kind: .turn, sessionID: Self.known)
        let waiting = try present([turn], holds: false)
        #expect(waiting.note == stale)
        #expect(waiting.notice(host: .local).details.map(\.text) == [stale])
        #expect(waiting.actions == [.cancel, .stopNow(title: "Restart Now")])
        #expect(try present([turn], holds: nil).note == stale + " This daemon holds new prompts until it restarts.")
        #expect(try present([], holds: false).note == nil)
    }

    @Test func actionsHoldAndRowsHaveTheirWords() {
        #expect(DaemonRestartPresentation.Action.restartWhenIdle.title == "Restart When Idle")
        #expect(DaemonRestartPresentation.Action.stopNow(title: "Quit Now").title == "Quit Now")
        #expect(DaemonRestartPresentation.Action.cancel.title == "Cancel Restart")
        #expect(DaemonRestartPresentation.Hold.title == "Hold new prompts until the restart")
        #expect(DaemonRestartPresentation.Hold.help.hasPrefix("On: new prompts wait"))
        #expect(DaemonRestartPresentation.Row(sessionID: Self.known, name: "n", detail: "d", stopAgent: nil).id == Self.known)
    }

    /// The card's buttons have ids that map back to the actions.
    @Test func theNoticeOffersDetailsAndTheActions() throws {
        let waiting = try #require(present(DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.known)], holdsNewWork: false)))
        let notice = waiting.notice(host: .local)
        #expect(notice.kind == .daemonRestart && notice.severity == .info && !notice.isEvent && notice.title == waiting.summary)
        #expect(notice.actions.map(\.id) == [DaemonRestartPresentation.detailsID, "daemon-restart-notice-cancel", "daemon-restart-notice-now"])
        #expect(notice.actions.map(\.symbol) == ["info.circle", nil, nil] && notice.actions[0].title == "Details")
        #expect(waiting.action(noticeID: "daemon-restart-notice-now") == .stopNow(title: "Restart Now"))
        #expect(waiting.action(noticeID: DaemonRestartPresentation.detailsID) == nil)
        // What Restart Now ends is said on the button and its confirmation.
        #expect(notice.actions.map(\.isDestructive) == [false, false, true] && notice.actions.last?.help?.contains("running turns") == true)
        // About to stop: progress with nothing to do.
        let idle = try #require(present(DaemonDrain(action: .restart, blockers: [], holdsNewWork: false))).notice(host: .local)
        #expect(idle.waitsToShow && idle.actions.isEmpty)
        // An update has no sessions to list; what holding means is on the card.
        let update = try #require(present(nil, pending: true)).notice(host: .local)
        #expect(update.actions.map(\.id) == ["daemon-restart-notice-when-idle", "daemon-restart-notice-now"])
        #expect(update.details.map(\.text) == ["Restarting when idle holds new prompts until the daemon restarts."])
    }

    @Test func theHoldingNoticeShowsOnlyWhileADrainHoldsAndWaits() throws {
        let host = HostRef.remote("studio")
        func holding(_ drain: DaemonDrain?) -> Notice? { DaemonRestartPresentation.holdingNotice(drain, hostName: "Studio", host: host) }
        let turn = DrainBlocker(kind: .turn, sessionID: Self.known)
        let restart = try #require(holding(DaemonDrain(action: .restart, blockers: [turn], holdsNewWork: true)))
        #expect(restart.title == "Studio restarts when its agents are idle. New prompts wait until then.")
        // Read-only and a condition: a paired device can't cancel it, and it shows at once.
        #expect(restart.kind.rawValue == "daemon-holding-notice" && restart.kind.level == .host && restart.host == host)
        #expect(restart.severity == .info && restart.actions.isEmpty && !restart.isEvent && !restart.waitsToShow)
        #expect(holding(DaemonDrain(action: .quit, blockers: [turn]))?.title
            == "Studio quits when its agents are idle. New prompts wait until then.")
        #expect(holding(DaemonDrain(action: .restart, blockers: [turn], holdsNewWork: false)) == nil)
        #expect(holding(DaemonDrain(action: .restart, blockers: [], holdsNewWork: true)) == nil)
        #expect(holding(nil) == nil)
    }
}
