import Foundation
import PercolatorClient
import PercolatorProtocol

/// What "Restart Daemon…" and "Quit Daemon…" ask first: both stop live terminals (they restart with a new shell) and
/// interrupt running agent turns. Pure, so the wording is testable.
public struct DaemonActionPrompt: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case restart, quit }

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

    public var confirmTitle: String {
        switch action {
        case .restart: String(localized: "Restart", bundle: #bundle)
        case .quit: String(localized: "Quit", bundle: #bundle)
        }
    }

    public var cancelTitle: String { String(localized: "Cancel", bundle: #bundle) }
    public var confirmIdentifier: String { action == .restart ? "restart-daemon-confirm-restart" : "quit-daemon-confirm-quit" }
    public var cancelIdentifier: String { action == .restart ? "restart-daemon-confirm-cancel" : "quit-daemon-confirm-cancel" }

    public var message: String {
        let verb: RunningWorkMessage.Verb = action == .restart ? .restarting : .stopping
        let text = RunningWorkMessage.message(for: work, verb: verb)
        guard work == LiveWork(runningTerminals: 0, busyAgents: 0) else { return text }
        return switch action {
        case .restart: text + " " + String(localized: "Percolator reconnects once it is back.", bundle: #bundle)
        case .quit: text + " " + String(localized: "Open Percolator to start it again.", bundle: #bundle)
        }
    }
}
