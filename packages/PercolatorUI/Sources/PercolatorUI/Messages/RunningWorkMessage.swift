import Foundation
import PercolatorProtocol

/// The confirmation text for stopping the daemon (a Replace, a Restart or a Quit): what is running, and that it stops.
/// Shared by the Mac's connection banner and `DaemonActionPrompt`, so they never drift.
public enum RunningWorkMessage {
    public enum Verb: Sendable { case replacing, restarting, stopping }

    public static var nothingRunning: String { String(localized: "Nothing is running in the daemon.", bundle: #bundle) }

    /// What the action stops, from the daemon's counts; nil (it couldn't report them) is not zero. Agent turns a stop
    /// cuts short are continued by the next daemon (#494).
    public static func message(for work: LiveWork?, verb: Verb) -> String {
        guard let work else {
            return String(localized: """
                This daemon can't report what's running. Any terminals and agents stop: terminals restart with a new \
                shell and running agent turns are continued once it is back.
                """, bundle: #bundle)
        }
        let terminals = work.runningTerminals
        let agents = work.busyAgents
        if terminals == 0, agents == 0 { return nothingRunning }
        let subject = subject(terminals: terminals, agents: agents)
        let running = terminals + agents == 1
            ? String(localized: "\(subject) is running.", bundle: #bundle)
            : String(localized: "\(subject) are running.", bundle: #bundle)
        let stops = switch verb {
        case .replacing:
            String(localized: """
                Replacing the daemon stops them: terminals restart with a new shell and running agent turns are \
                continued once it is back.
                """, bundle: #bundle)
        case .restarting:
            String(localized: """
                Restarting the daemon stops them: terminals restart with a new shell and running agent turns are \
                continued once it is back.
                """, bundle: #bundle)
        case .stopping:
            String(localized: """
                Quitting the daemon stops them: terminals restart with a new shell when it starts again and running \
                agent turns are continued then.
                """, bundle: #bundle)
        }
        return running + " " + stops
    }

    /// "2 terminals and 1 agent": the non-zero counts, singular for one. Shared with `RemoveProjectConfirmation`.
    static func subject(terminals: Int, agents: Int) -> String {
        var parts: [String] = []
        if terminals > 0 {
            parts.append(terminals == 1
                ? String(localized: "1 terminal", bundle: #bundle)
                : String(localized: "\(terminals) terminals", bundle: #bundle))
        }
        if agents > 0 {
            parts.append(agents == 1
                ? String(localized: "1 agent", bundle: #bundle)
                : String(localized: "\(agents) agents", bundle: #bundle))
        }
        return parts.joined(separator: String(localized: " and ", bundle: #bundle))
    }

    /// The counts a mismatch reports, nil unless it reported both.
    public static func work(_ details: VersionMismatch?) -> LiveWork? {
        guard let terminals = details?.runningTerminals, let agents = details?.busyAgents else { return nil }
        return LiveWork(runningTerminals: terminals, busyAgents: agents)
    }
}
