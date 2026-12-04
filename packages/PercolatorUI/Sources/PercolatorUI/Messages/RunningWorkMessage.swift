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
        if work.isIdle { return nothingRunning }
        let subject = subject(work)
        let running = work.runningTerminals + work.busyAgents + work.backgroundTasks == 1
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

    /// "2 terminals, 1 agent and 3 background tasks": the non-zero counts, singular for one. Shared with
    /// `RemoveProjectConfirmation`.
    static func subject(_ work: LiveWork) -> String {
        let terminals = work.runningTerminals
        let agents = work.busyAgents
        let tasks = work.backgroundTasks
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
        if tasks > 0 {
            parts.append(tasks == 1
                ? String(localized: "1 background task", bundle: #bundle)
                : String(localized: "\(tasks) background tasks", bundle: #bundle))
        }
        guard let last = parts.popLast() else { return "" }
        guard !parts.isEmpty else { return last }
        return parts.joined(separator: String(localized: ", ", bundle: #bundle)) + String(localized: " and ", bundle: #bundle) + last
    }

    /// The counts a mismatch reports, nil unless it reported terminals and agents. A daemon before 173 reports no
    /// background tasks (#1253): read as none, as it always was.
    public static func work(_ details: VersionMismatch?) -> LiveWork? {
        guard let terminals = details?.runningTerminals, let agents = details?.busyAgents else { return nil }
        return LiveWork(runningTerminals: terminals, busyAgents: agents, backgroundTasks: details?.backgroundTasks ?? 0)
    }
}
