import Foundation
import PercolatorProtocol

/// A restart the daemon waits to make (#494, #1248) as a toolbar pill and its popover, never a banner over the app: the
/// pill's title, one row per busy session (open it, stop its turn), the hold toggle and the actions. Also an older
/// daemon's update the person hasn't asked for yet (`DaemonStore.olderDaemonUpdatePending`). Pure; wording shared with
/// `DaemonDrainMessage`.
public struct DaemonRestartPresentation: Equatable, Sendable {
    /// One busy session.
    public struct Row: Equatable, Sendable, Identifiable {
        public let sessionID: SessionID
        public let name: String
        /// What it is doing, comma-separated.
        public let detail: String
        /// The agent whose turn Stop interrupts; nil when only background tasks or compaction block.
        public let stopAgent: AgentID?

        public var id: SessionID { sessionID }

        public init(sessionID: SessionID, name: String, detail: String, stopAgent: AgentID?) {
            self.sessionID = sessionID
            self.name = name
            self.detail = detail
            self.stopAgent = stopAgent
        }
    }

    /// The "Hold new prompts" toggle: only a drain whose daemon reports the flag can be retargeted.
    public struct Hold: Equatable, Sendable {
        public let isOn: Bool

        public init(isOn: Bool) {
            self.isOn = isOn
        }

        public static var title: String { String(localized: "Hold new prompts until the restart", bundle: #bundle) }
        public static var help: String {
            String(localized: "On: new prompts wait, so the restart comes sooner. Off: work goes on and the daemon restarts the first time nothing is busy.", bundle: #bundle)
        }
    }

    public enum Action: Equatable, Sendable {
        /// Ask an older daemon to restart once idle (it holds new prompts meanwhile).
        case restartWhenIdle
        /// Restart or quit now anyway.
        case stopNow(title: String)
        /// Give the drain up.
        case cancel

        public var title: String {
            switch self {
            case .restartWhenIdle: String(localized: "Restart When Idle", bundle: #bundle)
            case .stopNow(let title): title
            case .cancel: DaemonDrainMessage.cancelTitle
            }
        }
    }

    public let title: String
    /// The daemon is about to stop.
    public let showsSpinner: Bool
    public let summary: String
    public let rows: [Row]
    /// Blockers the daemon cut from its list.
    public let moreCount: Int
    public let hold: Hold?
    /// A line under the summary (what holding means when it can't be changed).
    public let note: String?
    public let actions: [Action]

    /// Nil when nothing is pending. A drain under way wins over a pending update. `olderDaemonDrainHolds`: that daemon's
    /// restart when idle would hold new prompts (it predates the hold flag). `staleExecutable`: the daemon runs from a
    /// copy that is gone or was an update's unpacked copy (`DaemonStore.daemonExecutableStale`, #1259).
    public init?(
        drain: DaemonDrain?, olderDaemonUpdatePending: Bool, olderDaemonDrainHolds: Bool = false, staleExecutable: Bool = false,
        sessions: [SessionID: Session]
    ) {
        guard let drain else {
            guard olderDaemonUpdatePending else { return nil }
            title = String(localized: "Update ready", bundle: #bundle)
            showsSpinner = false
            summary = staleExecutable
                ? String(localized: "The daemon runs from a copy of Percolator that is no longer installed. Restart it to finish the update.", bundle: #bundle)
                : String(localized: "The daemon runs an older version of Percolator. Restart it to update.", bundle: #bundle)
            rows = []
            moreCount = 0
            hold = nil
            note = olderDaemonDrainHolds
                ? String(localized: "Restarting when idle holds new prompts until the daemon restarts.", bundle: #bundle)
                : nil
            actions = [.restartWhenIdle, .stopNow(title: String(localized: "Restart Now", bundle: #bundle))]
            return
        }
        summary = DaemonDrainMessage.summary(drain)
        moreCount = max(drain.blockerCount - drain.blockers.count, 0)
        if drain.isIdle {
            title = drain.action == .quit ? String(localized: "Quitting…", bundle: #bundle) : String(localized: "Restarting…", bundle: #bundle)
            showsSpinner = true
            rows = []
            hold = nil
            note = nil
            actions = []
            return
        }
        rows = Self.rows(drain, sessions: sessions)
        // Busy sessions; blockers the daemon cut may be more of them: "3+".
        let busy = moreCount > 0 ? "\(rows.count)+" : "\(rows.count)"
        title = drain.action == .quit
            ? String(localized: "Quit pending · \(busy) busy", bundle: #bundle)
            : String(localized: "Restart pending · \(busy) busy", bundle: #bundle)
        showsSpinner = false
        hold = drain.holdsNewWork.map { Hold(isOn: $0) }
        note = drain.holdsNewWork == nil
            ? String(localized: "This daemon holds new prompts until it restarts.", bundle: #bundle)
            : nil
        actions = [.cancel, .stopNow(title: DaemonDrainMessage.nowTitle(drain))]
    }

    /// The blockers grouped by session, in the daemon's order.
    private static func rows(_ drain: DaemonDrain, sessions: [SessionID: Session]) -> [Row] {
        var order: [SessionID] = []
        var grouped: [SessionID: [DrainBlocker]] = [:]
        for blocker in drain.blockers {
            if grouped[blocker.sessionID] == nil { order.append(blocker.sessionID) }
            grouped[blocker.sessionID, default: []].append(blocker)
        }
        return order.map { id in
            let blockers = grouped[id] ?? []
            return Row(
                sessionID: id, name: DaemonDrainMessage.sessionName(id, in: sessions),
                detail: blockers.map(DaemonDrainMessage.what).joined(separator: ", "),
                stopAgent: blockers.first { $0.kind == .turn && $0.agentID != nil }?.agentID
            )
        }
    }

    /// While a drain holds new work and still waits: "Studio restarts when its agents are idle. New prompts wait until
    /// then." Clients that can't control the daemon (iOS) show it; nil otherwise.
    public static func holdingNotice(_ drain: DaemonDrain?, hostName: String) -> String? {
        guard let drain, drain.holds, !drain.isIdle else { return nil }
        return drain.action == .quit
            ? String(localized: "\(hostName) quits when its agents are idle. New prompts wait until then.", bundle: #bundle)
            : String(localized: "\(hostName) restarts when its agents are idle. New prompts wait until then.", bundle: #bundle)
    }
}
