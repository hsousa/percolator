import PercolatorClient
import PercolatorProtocol

/// What `ConnectionBanner` shows for This Mac's connection: why the window may be stale or empty, and what the person
/// can do about it. Pure: the banner renders it.
struct ConnectionBannerModel: Equatable {
    enum Action: Equatable { case replace, openSettings }
    let message: String?
    let showsSpinner: Bool
    let action: Action?
    /// The confirmation alert's text (nil when there is no replace).
    let confirmationMessage: String?

    /// Connected: nothing to say. Then a registration problem (it explains the missing daemon, and a failed Replace
    /// lands there). A mismatch the person must decide (declined by the policy, or a replace that didn't take) names
    /// both versions and offers Replace when something can replace the daemon, or says a Replace is under way.
    /// Otherwise the connection's. The initial `connecting` state says nothing, so the banner doesn't flash at launch.
    init(
        connection: DaemonStore.Connection, mismatch: MismatchInfo?, awaitingReplace: Bool, mismatchPersists: Bool,
        isReplacing: Bool = false, launchState: DaemonLauncher.State?, canReplace: Bool, app: AppVersion,
        appProtocol: Int = ProtocolVersion.current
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
        case .enabled?, nil:
            break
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
            return
        }
        let message: String? = switch connection {
        case .connected, .connecting: nil
        case .reconnecting: String(localized: "Reconnecting to the daemon…")
        // The automatic replacement is in flight.
        case .versionMismatch: String(localized: "Restarting the daemon: it is a different version.")
        // Only a remote host's store blocks (#158 words it); kept neutral for completeness.
        case .blocked: String(localized: "Can't connect to the daemon.")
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
        guard let terminals = details?.runningTerminals, let agents = details?.busyAgents else {
            return String(localized: """
                This daemon can't report what's running. Any terminals and agents stop: terminals restart with a new \
                shell and agents lose the turn in progress.
                """)
        }
        if terminals == 0, agents == 0 { return String(localized: "Nothing is running in the daemon.") }
        // Singular and plural forms are the String Catalog's plural variations (Localizable.xcstrings).
        var parts: [String] = []
        if terminals > 0 { parts.append(String(localized: "\(terminals) terminals")) }
        if agents > 0 { parts.append(String(localized: "\(agents) agents")) }
        let subject = parts.joined(separator: String(localized: " and "))
        let running = terminals + agents == 1
            ? String(localized: "\(subject) is running.")
            : String(localized: "\(subject) are running.")
        let stops = String(localized: """
            Replacing the daemon stops them: terminals restart with a new shell and agents lose the turn in progress.
            """)
        return running + " " + stops
    }
}
