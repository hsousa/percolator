import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What `ConnectionBanner` shows for This Mac's connection: why the window may be stale or empty, and what the person
/// can do about it. Pure: the banner renders it.
struct ConnectionBannerModel: Equatable {
    /// `restartNow`: replace a daemon that waits for idle agents (#494) anyway; confirmed like `replace`.
    enum Action: Equatable { case replace, restartNow, openSettings, startDaemon }
    let message: String?
    let showsSpinner: Bool
    let action: Action?
    /// The confirmation alert's text (nil when there is no replace).
    let confirmationMessage: String?
    /// Beside Replace: ask the older daemon to restart once its agents are idle (#494; it drains).
    var offersRestartWhenIdle = false

    /// Connected: nothing to say. Then a registration problem (it explains the missing daemon, and a failed Replace
    /// lands there). A mismatch the person must decide (declined by the policy, or a replace that didn't take) names
    /// both versions and offers Replace when something can replace the daemon, or says a Replace is under way.
    /// A Start Daemon under way says so with a spinner; one that gave up (`startFailed`) says so and offers Start Daemon
    /// again, as does a daemon that was quit (the menu bar's Quit Daemon). Otherwise the connection's. The initial
    /// `connecting` state says nothing, so the banner doesn't flash at launch.
    init(
        connection: DaemonStore.Connection, mismatch: MismatchInfo?, awaitingReplace: Bool, mismatchPersists: Bool,
        isReplacing: Bool = false, isStartingDaemon: Bool = false, startFailed: Bool = false,
        launchState: DaemonLauncher.State?, canReplace: Bool, app: AppVersion, appProtocol: Int = ProtocolVersion.current
    ) {
        if case .connected = connection {
            self.init(message: nil, showsSpinner: false, action: nil, confirmationMessage: nil)
            return
        }
        switch launchState {
        case .requiresApproval?:
            self.init(
                message: String(localized: "Allow Percolator's background service in System Settings → Login Items."),
                showsSpinner: false, action: .openSettings, confirmationMessage: nil
            )
            return
        case .failed(let reason)?:
            self.init(
                message: String(localized: "Couldn't start the background service: \(reason)"),
                showsSpinner: false, action: nil, confirmationMessage: nil
            )
            return
        case .repairFailed?:
            // Only System Settings can clear a launchd job the app's own unregister + register left broken (#1242).
            self.init(
                message: String(
                    localized: "The background service won't start. Turn Percolator off and on in System Settings → Login Items."
                ),
                showsSpinner: false, action: .openSettings, confirmationMessage: nil
            )
            return
        case .enabled?, nil:
            break
        }
        if case .versionMismatch = connection, let drain = mismatch?.drain {
            // The daemon restarts itself once idle: say what it waits for; Restart Now replaces it anyway.
            if isReplacing {
                self.init(message: String(localized: "Replacing the daemon…"), showsSpinner: true, action: nil, confirmationMessage: nil)
                return
            }
            let offersNow = canReplace && !drain.isIdle
            self.init(
                message: DaemonDrainMessage.summary(drain), showsSpinner: true, action: offersNow ? .restartNow : nil,
                confirmationMessage: offersNow ? Self.confirmation(mismatch?.details) : nil
            )
            return
        }
        if mismatchPersists || awaitingReplace {
            if isReplacing {
                self.init(
                    message: String(localized: "Replacing the daemon…"), showsSpinner: true, action: nil,
                    confirmationMessage: nil
                )
                return
            }
            let clause = Self.versionClause(mismatch, app: app, appProtocol: appProtocol)
            let message = mismatchPersists
                ? String(localized: "Another copy of Percolator owns the daemon.") + " " + clause
                : clause
            self.init(
                message: message, showsSpinner: false, action: canReplace ? .replace : nil,
                confirmationMessage: canReplace ? Self.confirmation(mismatch?.details) : nil
            )
            offersRestartWhenIdle = canReplace && !mismatchPersists
                && DaemonReplacePolicy.canRequestDrain(mismatch?.details, appProtocol: appProtocol)
            return
        }
        if isStartingDaemon {
            self.init(
                message: String(localized: "Starting the daemon…"), showsSpinner: true, action: nil, confirmationMessage: nil
            )
            return
        }
        if startFailed {
            self.init(
                message: String(localized: "The daemon didn't start."), showsSpinner: false, action: .startDaemon,
                confirmationMessage: nil
            )
            return
        }
        if case .stopped = connection {
            self.init(
                message: String(localized: "The daemon is stopped."), showsSpinner: false, action: .startDaemon,
                confirmationMessage: nil
            )
            return
        }
        if case .blocked(let reason) = connection {
            // Only This Mac's store reaches this banner; it blocks only on a socket path too long to dial
            // (`SocketPathTooLongError`): nothing retries, so no spinner, and the reason says what to change.
            self.init(
                message: String(localized: "Can't connect to the daemon: \(reason)"), showsSpinner: false, action: nil,
                confirmationMessage: nil
            )
            return
        }
        let message: String? = switch connection {
        // `.stopped` and `.blocked` were answered above.
        case .connected, .connecting, .stopped, .blocked: nil
        case .reconnecting: String(localized: "Reconnecting to the daemon…")
        // The automatic replacement is in flight.
        case .versionMismatch: String(localized: "Restarting the daemon: it is a different version.")
        }
        self.init(message: message, showsSpinner: message != nil, action: nil, confirmationMessage: nil)
    }

    private init(message: String?, showsSpinner: Bool, action: Action?, confirmationMessage: String?) {
        self.message = message
        self.showsSpinner = showsSpinner
        self.action = action
        self.confirmationMessage = confirmationMessage
    }

    /// Both versions, and which way the difference goes (a newer daemon suggests updating this app instead). Without
    /// the daemon's answer (the store records it before asking, so not expected) it says only that the versions differ.
    private static func versionClause(_ mismatch: MismatchInfo?, app: AppVersion, appProtocol p: Int) -> String {
        let version = app.display
        guard let mismatch else {
            return String(localized: "This app is Percolator \(version) (protocol \(p)); the daemon runs another version.")
        }
        guard let details = mismatch.details else {
            return String(localized: "This app is Percolator \(version) (protocol \(p)); the daemon differs (\(mismatch.message)).")
        }
        let daemon = details.daemonVersion
        let dp = details.protocolVersion
        if dp > p {
            return String(localized: """
                The daemon (Percolator \(daemon), protocol \(dp)) is newer than this app (\(version), protocol \(p)). \
                Update this app, or replace the daemon with this copy.
                """)
        }
        return String(localized: """
            This app is Percolator \(version) (protocol \(p)); the daemon is \(daemon) (protocol \(dp)). \
            Replace it to continue.
            """)
    }

    /// What replacing stops, from the daemon's counts; a count it couldn't report is not zero.
    private static func confirmation(_ details: VersionMismatch?) -> String {
        RunningWorkMessage.message(for: RunningWorkMessage.work(details), verb: .replacing)
    }
}
