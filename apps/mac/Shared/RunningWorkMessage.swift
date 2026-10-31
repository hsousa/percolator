import PercolatorProtocol

/// The confirmation text for stopping the daemon (a Replace, a Restart or a Quit): what is running, and that it stops.
/// Shared by `ConnectionBannerModel` and `DaemonActionPrompt`, so they never drift.
enum RunningWorkMessage {
    enum Verb { case replacing, restarting, stopping }

    static let nothingRunning = String(localized: "Nothing is running in the daemon.")

    /// What the action stops, from the daemon's counts; nil (it couldn't report them) is not zero.
    static func message(for work: LiveWork?, verb: Verb) -> String {
        guard let work else {
            return String(localized: """
                This daemon can't report what's running. Any terminals and agents stop: terminals restart with a new \
                shell and agents lose the turn in progress.
                """)
        }
        let terminals = work.runningTerminals
        let agents = work.busyAgents
        if terminals == 0, agents == 0 { return nothingRunning }
        // Singular and plural forms are the String Catalog's plural variations (Localizable.xcstrings).
        var parts: [String] = []
        if terminals > 0 { parts.append(String(localized: "\(terminals) terminals")) }
        if agents > 0 { parts.append(String(localized: "\(agents) agents")) }
        let subject = parts.joined(separator: String(localized: " and "))
        let running = terminals + agents == 1
            ? String(localized: "\(subject) is running.")
            : String(localized: "\(subject) are running.")
        let stops = switch verb {
        case .replacing:
            String(localized: """
                Replacing the daemon stops them: terminals restart with a new shell and agents lose the turn in progress.
                """)
        case .restarting:
            String(localized: """
                Restarting the daemon stops them: terminals restart with a new shell and agents lose the turn in progress.
                """)
        case .stopping:
            String(localized: """
                Quitting the daemon stops them: terminals restart with a new shell when it starts again and agents lose \
                the turn in progress.
                """)
        }
        return running + " " + stops
    }

    /// The counts a mismatch reports, nil unless it reported both.
    static func work(_ details: VersionMismatch?) -> LiveWork? {
        guard let terminals = details?.runningTerminals, let agents = details?.busyAgents else { return nil }
        return LiveWork(runningTerminals: terminals, busyAgents: agents)
    }
}
