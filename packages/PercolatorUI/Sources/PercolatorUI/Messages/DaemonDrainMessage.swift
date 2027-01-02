import Foundation
import PercolatorProtocol

/// What a daemon waiting for idle agents (#494, `DaemonDrain`) is shown as: one summary line, and one line per blocker
/// naming its session. Pure, shared by every client's drain banner.
public enum DaemonDrainMessage {
    /// Blocker lines shown at most; the rest are counted.
    public static let maxLines = 5

    /// "Restarting once agents are idle: waiting for 1 turn and 2 background tasks." An idle drain is about to stop.
    public static func summary(_ drain: DaemonDrain) -> String {
        if drain.isIdle {
            return drain.action == .quit
                ? String(localized: "Quitting the daemon…", bundle: #bundle)
                : String(localized: "Restarting the daemon…", bundle: #bundle)
        }
        let waiting = String(localized: "waiting for \(waitingFor(drain))", bundle: #bundle)
        return drain.action == .quit
            ? String(localized: "Quitting the daemon once agents are idle: \(waiting).", bundle: #bundle)
            : String(localized: "Restarting the daemon once agents are idle: \(waiting).", bundle: #bundle)
    }

    /// "1 turn and 2 background tasks": the non-zero counts of what blocks (`blockerCount` stands in for kinds cut).
    static func waitingFor(_ drain: DaemonDrain) -> String {
        let turns = drain.blockers.count { $0.kind == .turn || $0.kind == .housekeeping || $0.kind == .unknown }
        let tasks = drain.blockers.count { $0.kind == .task }
        let clones = drain.clones ?? 0
        let cut = cutCount(drain)
        var parts: [String] = []
        if turns > 0 {
            parts.append(turns == 1 ? String(localized: "1 turn", bundle: #bundle) : String(localized: "\(turns) turns", bundle: #bundle))
        }
        if tasks > 0 {
            parts.append(tasks == 1
                ? String(localized: "1 background task", bundle: #bundle)
                : String(localized: "\(tasks) background tasks", bundle: #bundle))
        }
        if clones > 0 { parts.append(cloneCount(clones)) }
        if cut > 0 { parts.append(String(localized: "\(cut) more", bundle: #bundle)) }
        return parts.joined(separator: String(localized: " and ", bundle: #bundle))
    }

    /// Session blockers the daemon cut from its list: clones are counted beside them (#1726).
    static func cutCount(_ drain: DaemonDrain) -> Int { max(drain.blockerCount - drain.blockers.count - (drain.clones ?? 0), 0) }

    private static func cloneCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 clone", bundle: #bundle) : String(localized: "\(count) clones", bundle: #bundle)
    }

    /// One line per blocker, "<session>: <what>", at most `maxLines` (then "and N more"). A session this client doesn't
    /// know reads "A session".
    public static func lines(_ drain: DaemonDrain, sessions: [SessionID: Session]) -> [String] {
        var lines = drain.blockers.prefix(maxLines).map { blocker in
            "\(sessionName(blocker.sessionID, in: sessions)): \(what(blocker))"
        }
        let rest = drain.blockerCount - (drain.clones ?? 0) - lines.count
        if rest > 0 { lines.append(String(localized: "and \(rest) more", bundle: #bundle)) }
        if let clones = drain.clones { lines.append(cloneCount(clones)) }
        return lines
    }

    /// A blocker's session name; one this client doesn't know reads "A session".
    static func sessionName(_ id: SessionID, in sessions: [SessionID: Session]) -> String {
        sessions[id]?.name ?? String(localized: "A session", bundle: #bundle)
    }

    /// What a blocker is doing: "working", "compacting its conversation", or the task's title.
    static func what(_ blocker: DrainBlocker) -> String {
        switch blocker.kind {
        case .turn, .unknown: String(localized: "working", bundle: #bundle)
        case .housekeeping: String(localized: "compacting its conversation", bundle: #bundle)
        case .task: blocker.title ?? String(localized: "a background task", bundle: #bundle)
        }
    }

    /// The button that stops now anyway.
    public static func nowTitle(_ drain: DaemonDrain) -> String {
        drain.action == .quit ? String(localized: "Quit Now", bundle: #bundle) : String(localized: "Restart Now", bundle: #bundle)
    }

    public static var cancelTitle: String { String(localized: "Cancel Restart", bundle: #bundle) }
}
