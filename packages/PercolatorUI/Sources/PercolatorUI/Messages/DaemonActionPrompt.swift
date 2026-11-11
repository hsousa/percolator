import Foundation
import PercolatorClient
import PercolatorProtocol

/// What "Restart Daemon…" and "Quit Daemon…" ask first: the default waits for agents to go idle (#494); "now" stops
/// live terminals (they restart with a new shell) and interrupts running agent turns (continued after a restart). Pure,
/// so the wording is testable.
public struct DaemonActionPrompt: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case restart, quit }
    /// The person's answer.
    public enum Choice: Equatable, Sendable { case whenIdle, now, cancel }

    public let action: Action
    /// What the action would stop; nil when the daemon's work is unknown (not connected, or it can't report it).
    public let work: LiveWork?

    public init(action: Action, work: LiveWork?) {
        self.action = action
        self.work = work
    }

    /// The store's sessions are the daemon's work only while connected; after a drop they are stale. Under a version
    /// mismatch the daemon's own answer (`mismatch.details`) is what is known; with neither, the work is unknown.
    public init(action: Action, sessions: [Session], connection: DaemonStore.Connection, mismatch: MismatchInfo?) {
        switch connection {
        case .connected:
            self.init(action: action, work: LiveWork.count(in: sessions))
        case .versionMismatch:
            self.init(action: action, work: RunningWorkMessage.work(mismatch?.details))
        case .connecting, .reconnecting, .blocked, .stopped:
            self.init(action: action, work: nil)
        }
    }

    public var title: String {
        switch action {
        case .restart: String(localized: "Restart the daemon?", bundle: #bundle)
        case .quit: String(localized: "Quit the daemon?", bundle: #bundle)
        }
    }

    /// The default: wait for agents to go idle (an idle daemon stops at once, so then it just reads Restart/Quit).
    public var confirmTitle: String {
        switch (action, offersNow) {
        case (.restart, true): String(localized: "Restart When Idle", bundle: #bundle)
        case (.restart, false): String(localized: "Restart", bundle: #bundle)
        case (.quit, true): String(localized: "Quit When Idle", bundle: #bundle)
        case (.quit, false): String(localized: "Quit", bundle: #bundle)
        }
    }

    /// Stop now: offered only while something may be running (unknown counts included).
    public var nowTitle: String? {
        guard offersNow else { return nil }
        return switch action {
        case .restart: String(localized: "Restart Now", bundle: #bundle)
        case .quit: String(localized: "Quit Now", bundle: #bundle)
        }
    }

    /// Whether Return cancels: terminals never block a drain, so while any may run (unknown counts included) a stray
    /// Return must not stop them; otherwise Return waits for idle agents, which loses nothing.
    public var returnCancels: Bool { work.map { $0.runningTerminals > 0 } ?? true }

    private var offersNow: Bool { work != LiveWork(runningTerminals: 0, busyAgents: 0) }

    public var cancelTitle: String { String(localized: "Cancel", bundle: #bundle) }
    public var confirmIdentifier: String { action == .restart ? "restart-daemon-confirm-restart" : "quit-daemon-confirm-quit" }
    public var nowIdentifier: String { action == .restart ? "restart-daemon-confirm-now" : "quit-daemon-confirm-now" }
    public var cancelIdentifier: String { action == .restart ? "restart-daemon-confirm-cancel" : "quit-daemon-confirm-cancel" }

    public var message: String {
        let verb: RunningWorkMessage.Verb = action == .restart ? .restarting : .stopping
        let text = RunningWorkMessage.message(for: work, verb: verb)
        guard work == LiveWork(runningTerminals: 0, busyAgents: 0) else {
            let idle = switch action {
            case .restart: String(localized: """
                Restart When Idle waits for running turns and background tasks to finish; prompts sent meanwhile are sent \
                after the restart.
                """, bundle: #bundle)
            case .quit: String(localized: """
                Quit When Idle waits for running turns and background tasks to finish.
                """, bundle: #bundle)
            }
            return text + " " + idle
        }
        return switch action {
        case .restart: text + " " + String(localized: "Percolator reconnects once it is back.", bundle: #bundle)
        case .quit: text + " " + String(localized: "Open Percolator to start it again.", bundle: #bundle)
        }
    }
}
