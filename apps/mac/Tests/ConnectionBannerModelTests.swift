import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct ConnectionBannerModelTests {
    static let app = AppVersion(short: "1.2", build: "34")
    static let older = VersionMismatch(daemonVersion: "1.1", protocolVersion: 25, runningTerminals: 0, busyAgents: 0)
    static let olderClause =
        "This app is Percolator 1.2 (34) (protocol 26); the daemon is 1.1 (protocol 25). Replace it to continue."
    static let nothingRunning = "Nothing is running in the daemon."
    static let unknownCounts = "This daemon can't report what's running. Any terminals and agents stop: terminals "
        + "restart with a new shell and running agent turns are continued once it is back."

    private func model(
        connection: DaemonStore.Connection = .versionMismatch, details: VersionMismatch? = older, message: String = "differs",
        mismatch: Bool = true, awaitingReplace: Bool = false, mismatchPersists: Bool = false, isReplacing: Bool = false,
        isStartingDaemon: Bool = false, startFailed: Bool = false,
        launchState: DaemonLauncher.State? = .enabled, canReplace: Bool = true, appProtocol: Int = 26
    ) -> ConnectionBannerModel {
        ConnectionBannerModel(
            connection: connection, mismatch: mismatch ? MismatchInfo(message: message, details: details) : nil,
            awaitingReplace: awaitingReplace, mismatchPersists: mismatchPersists, isReplacing: isReplacing,
            isStartingDaemon: isStartingDaemon, startFailed: startFailed, launchState: launchState,
            canReplace: canReplace, app: Self.app, appProtocol: appProtocol
        )
    }

    // MARK: Messages and actions

    @Test func connectedSaysNothing() {
        let banner = model(connection: .connected(daemonVersion: "1.1"), awaitingReplace: true, mismatchPersists: true)
        #expect(banner.message == nil)
        #expect(banner.action == nil)
        #expect(banner.confirmationMessage == nil)
        #expect(!banner.showsSpinner)
    }

    @Test func blockedSaysWhyWithoutASpinner() {
        let reason = SocketPathTooLongError(path: "/long/percolator.sock", bytes: 140, limit: 103).description
        let banner = model(connection: .blocked(reason: reason), mismatch: false)
        #expect(banner.message == "Can't connect to the daemon: \(reason)")
        #expect(banner.message?.contains("use a shorter PERCOLATOR_HOME") == true)
        #expect(!banner.showsSpinner)
        #expect(banner.action == nil)
    }

    @Test func connectingSaysNothing() {
        let banner = model(connection: .connecting, mismatch: false)
        #expect(banner.message == nil)
        #expect(banner.action == nil)
    }

    @Test func anAutomaticReplaceInFlightSpinsWithoutAnAction() {
        let banner = model()
        #expect(banner.message == "Restarting the daemon: it is a different version.")
        #expect(banner.showsSpinner)
        #expect(banner.action == nil)
        #expect(banner.confirmationMessage == nil)
    }

    @Test func awaitingReplaceNamesBothVersionsAndOffersReplace() {
        let banner = model(awaitingReplace: true)
        #expect(banner.message == Self.olderClause)
        #expect(!banner.showsSpinner)
        #expect(banner.action == .replace)
        #expect(banner.confirmationMessage == Self.nothingRunning)
    }

    @Test func aPersistingMismatchSaysAnotherCopyOwnsTheDaemon() {
        let banner = model(mismatchPersists: true)
        #expect(banner.message == "Another copy of Percolator owns the daemon. " + Self.olderClause)
        #expect(!banner.showsSpinner)
        #expect(banner.action == .replace)
    }

    @Test func anEqualProtocolUsesTheOlderClause() {
        let equal = VersionMismatch(daemonVersion: "1.2", protocolVersion: 26, runningTerminals: 0, busyAgents: 0)
        let banner = model(details: equal, awaitingReplace: true)
        #expect(banner.message
            == "This app is Percolator 1.2 (34) (protocol 26); the daemon is 1.2 (protocol 26). Replace it to continue.")
    }

    @Test func aNewerDaemonSuggestsUpdatingThisApp() {
        let newer = VersionMismatch(daemonVersion: "2.0", protocolVersion: 27, runningTerminals: 0, busyAgents: 0)
        let banner = model(details: newer, awaitingReplace: true)
        #expect(banner.message == "The daemon (Percolator 2.0, protocol 27) is newer than this app (1.2 (34), protocol 26). "
            + "Update this app, or replace the daemon with this copy.")
        #expect(banner.action == .replace)
    }

    @Test func aDaemonWithoutDetailsIsDescribedByItsMessage() {
        let banner = model(details: nil, message: "protocol 25 != 26", awaitingReplace: true)
        #expect(banner.message == "This app is Percolator 1.2 (34) (protocol 26); the daemon differs (protocol 25 != 26).")
        #expect(banner.confirmationMessage == Self.unknownCounts)
    }

    @Test func withoutAReplacerThereIsNoActionAndNoConfirmation() {
        for banner in [model(awaitingReplace: true, canReplace: false), model(mismatchPersists: true, canReplace: false)] {
            #expect(banner.message != nil)
            #expect(banner.action == nil)
            #expect(banner.confirmationMessage == nil)
            #expect(!banner.showsSpinner)
        }
    }

    @Test func withoutTheDaemonsAnswerTheClauseIsNeutral() {
        let neutral = "This app is Percolator 1.2 (34) (protocol 26); the daemon runs another version."
        let awaiting = model(mismatch: false, awaitingReplace: true)
        #expect(awaiting.message == neutral)
        #expect(!awaiting.showsSpinner)
        #expect(awaiting.action == .replace)
        #expect(awaiting.confirmationMessage == Self.unknownCounts)
        #expect(model(mismatch: false, mismatchPersists: true).message
            == "Another copy of Percolator owns the daemon. " + neutral)
    }

    @Test func aReplaceUnderWaySpinsAndOffersNothing() {
        for banner in [model(awaitingReplace: true, isReplacing: true), model(mismatchPersists: true, isReplacing: true)] {
            #expect(banner.message == "Replacing the daemon…")
            #expect(banner.showsSpinner)
            #expect(banner.action == nil)
            #expect(banner.confirmationMessage == nil)
        }
    }

    /// A Replace that failed lands in the launch state: it must show, not the stale "Replace it to continue."
    @Test(arguments: [(true, false), (false, true)])
    func aRegistrationProblemWinsOverAMismatch(awaitingReplace: Bool, mismatchPersists: Bool) {
        let approval = model(
            awaitingReplace: awaitingReplace, mismatchPersists: mismatchPersists, launchState: .requiresApproval
        )
        #expect(approval.message == "Allow Percolator's background service in System Settings → Login Items.")
        #expect(!approval.showsSpinner)
        #expect(approval.action == .openSettings)
        #expect(approval.confirmationMessage == nil)
        let failed = model(
            awaitingReplace: awaitingReplace, mismatchPersists: mismatchPersists, isReplacing: true,
            launchState: .failed("boom")
        )
        #expect(failed.message == "Couldn't start the background service: boom")
        #expect(!failed.showsSpinner)
        #expect(failed.action == nil)
        #expect(failed.confirmationMessage == nil)
    }

    // MARK: Launch state and connection (unchanged from before)

    @Test func approvalNeededWarnsAndOpensSettings() {
        let banner = model(connection: .reconnecting(attempt: 1), mismatch: false, launchState: .requiresApproval)
        #expect(banner.message == "Allow Percolator's background service in System Settings → Login Items.")
        #expect(!banner.showsSpinner)
        #expect(banner.action == .openSettings)
    }

    @Test func aFailedRegistrationWarnsWithoutAnAction() {
        let banner = model(connection: .reconnecting(attempt: 1), mismatch: false, launchState: .failed("boom"))
        #expect(banner.message == "Couldn't start the background service: boom")
        #expect(!banner.showsSpinner)
        #expect(banner.action == nil)
    }

    /// #1242: launchd's job stayed broken after the app re-registered it; the person's fix is the Login Items toggle.
    @Test func aFailedRepairSaysWhatToDoAndOpensLoginItems() {
        let banner = model(connection: .reconnecting(attempt: 1), mismatch: false, launchState: .repairFailed)
        #expect(
            banner.message == "The background service won't start. Turn Percolator off and on in System Settings → Login Items."
        )
        #expect(!banner.showsSpinner)
        #expect(banner.action == .openSettings)
    }

    @Test func reconnectingSpins() {
        for state in [DaemonLauncher.State.enabled, nil] {
            let banner = model(connection: .reconnecting(attempt: 2), mismatch: false, launchState: state)
            #expect(banner.message == "Reconnecting to the daemon…")
            #expect(banner.showsSpinner)
            #expect(banner.action == nil)
        }
    }

    // MARK: Confirmation text

    static let stops = " Replacing the daemon stops them: terminals restart with a new shell and running agent turns are continued once it is back."

    @Test(arguments: [
        (0, 0, nothingRunning),
        (1, 0, "1 terminal is running." + stops),
        (2, 0, "2 terminals are running." + stops),
        (0, 1, "1 agent is running." + stops),
        (0, 2, "2 agents are running." + stops),
        (1, 1, "1 terminal and 1 agent are running." + stops),
        (2, 3, "2 terminals and 3 agents are running." + stops),
    ] as [(Int, Int, String)])
    func theConfirmationCountsWhatIsRunning(terminals: Int, agents: Int, expected: String) {
        let details = VersionMismatch(daemonVersion: "1.1", protocolVersion: 25, runningTerminals: terminals, busyAgents: agents)
        #expect(model(details: details, awaitingReplace: true).confirmationMessage == expected)
    }

    @Test(arguments: [(nil, 0), (0, nil), (nil, nil)] as [(Int?, Int?)])
    func anUnknownCountMeansTheDaemonCantReport(terminals: Int?, agents: Int?) {
        let details = VersionMismatch(daemonVersion: "1.1", protocolVersion: 25, runningTerminals: terminals, busyAgents: agents)
        #expect(model(details: details, awaitingReplace: true).confirmationMessage == Self.unknownCounts)
    }

    @Test func aStoppedDaemonOffersStartDaemon() {
        let banner = model(connection: .stopped, mismatch: false)
        #expect(banner.message == "The daemon is stopped.")
        #expect(!banner.showsSpinner)
        #expect(banner.action == .startDaemon)
        #expect(banner.confirmationMessage == nil)
    }

    @Test func aStoppedDaemonWithoutALaunchStateStillOffersStartDaemon() {
        #expect(model(connection: .stopped, mismatch: false, launchState: nil).action == .startDaemon)
    }

    @Test func aRegistrationProblemStillWinsOverStopped() {
        #expect(model(connection: .stopped, mismatch: false, launchState: .requiresApproval).action == .openSettings)
        let failed = model(connection: .stopped, mismatch: false, launchState: .failed("nope"))
        #expect(failed.action == nil)
        #expect(failed.message == "Couldn't start the background service: nope")
    }

    /// While Start Daemon runs, whatever the store is going through (the quit daemon's end, a retry), the banner spins
    /// and offers nothing; once connected it says nothing.
    @Test(arguments: [DaemonStore.Connection.stopped, .connecting, .reconnecting(attempt: 2)])
    func aRunningStartSpinsWithNoButton(connection: DaemonStore.Connection) {
        let banner = model(connection: connection, mismatch: false, isStartingDaemon: true)
        #expect(banner.message == "Starting the daemon…")
        #expect(banner.showsSpinner)
        #expect(banner.action == nil)
        #expect(model(connection: .connected(daemonVersion: "1"), mismatch: false, isStartingDaemon: true).message == nil)
    }

    @Test func aStartThatGaveUpSaysSoAndOffersStartAgain() {
        let banner = model(connection: .reconnecting(attempt: 9), mismatch: false, startFailed: true)
        #expect(banner.message == "The daemon didn't start.")
        #expect(!banner.showsSpinner)
        #expect(banner.action == .startDaemon)
    }

    @Test func aMismatchOrRegistrationProblemWinsOverAStart() {
        #expect(model(awaitingReplace: true, isStartingDaemon: true).action == .replace)
        #expect(model(connection: .stopped, mismatch: false, isStartingDaemon: true, launchState: .requiresApproval).action == .openSettings)
    }

    // MARK: Restart when idle (#494)

    static let draining = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"))])
    static let drains = DaemonDrain.firstProtocol

    @Test func aDaemonWaitingForIdleAgentsSaysWhatItWaitsForAndOffersRestartNow() {
        let details = VersionMismatch(daemonVersion: "1.1", protocolVersion: Self.drains, runningTerminals: 1, busyAgents: 1, drain: Self.draining)
        let banner = model(details: details, awaitingReplace: true, appProtocol: Self.drains + 1)
        #expect(banner.message == "Restarting the daemon once agents are idle: waiting for 1 turn.")
        #expect(banner.showsSpinner)
        #expect(banner.action == .restartNow)
        #expect(banner.confirmationMessage?.hasPrefix("1 terminal and 1 agent are running.") == true)
        #expect(!banner.offersRestartWhenIdle)
        // Nothing to offer without a replacer, or once it's idle (the daemon stops by itself).
        #expect(model(details: details, canReplace: false, appProtocol: Self.drains + 1).action == nil)
        var idle = details
        idle.drain = DaemonDrain(action: .restart, blockers: [])
        let stopping = model(details: idle, appProtocol: Self.drains + 1)
        #expect(stopping.message == "Restarting the daemon…")
        #expect(stopping.action == nil)
        #expect(model(details: details, isReplacing: true, appProtocol: Self.drains + 1).message == "Replacing the daemon…")
    }

    @Test func anOlderDaemonThatDrainsOffersRestartWhenIdleBesideReplace() {
        let details = VersionMismatch(daemonVersion: "1.1", protocolVersion: Self.drains, runningTerminals: 2, busyAgents: 0)
        let banner = model(details: details, awaitingReplace: true, appProtocol: Self.drains + 1)
        #expect(banner.action == .replace)
        #expect(banner.offersRestartWhenIdle)
        // Not a daemon that predates drains, a newer one, a persisting mismatch or without a replacer.
        #expect(!model(awaitingReplace: true, appProtocol: Self.drains + 1).offersRestartWhenIdle)
        #expect(!model(details: details, awaitingReplace: true, appProtocol: Self.drains).offersRestartWhenIdle)
        #expect(!model(details: details, mismatchPersists: true, appProtocol: Self.drains + 1).offersRestartWhenIdle)
        #expect(!model(details: details, awaitingReplace: true, canReplace: false, appProtocol: Self.drains + 1).offersRestartWhenIdle)
    }

    // MARK: The notice (#1513)

    @Test func nothingToSayIsNoNotice() {
        #expect(model(connection: .connected(daemonVersion: "1.1"), mismatch: false).notice == nil)
        #expect(model(connection: .connecting, mismatch: false).notice == nil)
    }

    @Test func progressIsInformationAFailureAnErrorTheRestAWarning() {
        let reconnecting = model(connection: .reconnecting(attempt: 1), mismatch: false).notice
        #expect(reconnecting?.severity == .info && reconnecting?.waitsToShow == true && reconnecting?.host == .local)
        #expect(model(connection: .stopped, mismatch: false).notice?.severity == .warning)
        #expect(model(awaitingReplace: true).notice?.severity == .warning)
        #expect(model(launchState: .requiresApproval).notice?.severity == .warning)
        for failure in [
            model(connection: .stopped, mismatch: false, startFailed: true), model(launchState: .failed("boom")),
            model(launchState: .repairFailed), model(connection: .blocked(reason: "long"), mismatch: false),
        ] {
            #expect(failure.notice?.severity == .error, "\(failure.message ?? "")")
        }
    }

    @Test func itsButtonsKeepTheirIDs() {
        #expect(model(connection: .stopped, mismatch: false).notice?.actions.map(\.id) == ["start-daemon-button"])
        #expect(model(launchState: .requiresApproval).notice?.actions.map(\.id) == ["open-login-items-button"])
        let drains = VersionMismatch(daemonVersion: "1.1", protocolVersion: Self.drains, runningTerminals: 2, busyAgents: 0)
        #expect(model(details: drains, awaitingReplace: true, appProtocol: Self.drains + 1).notice?.actions.map(\.id)
            == ["restart-when-idle-button", "replace-daemon-button"])
        let waiting = VersionMismatch(daemonVersion: "1.1", protocolVersion: Self.drains, runningTerminals: 1, busyAgents: 1, drain: Self.draining)
        let restart = model(details: waiting, awaitingReplace: true, appProtocol: Self.drains + 1).notice
        // It spins for as long as agents work, with something to do: shown at once.
        #expect(restart?.actions.map(\.id) == ["replace-daemon-now-button"] && restart?.waitsToShow == false)
    }

    @Test func anUnverifiedAppOffersToVerifyAgain() {
        #expect(ConnectionBannerModel.unverified.kind == .personUnverified)
        #expect(ConnectionBannerModel.unverified.actions.map(\.id) == ["person-unverified-verify-again"])
    }
}
