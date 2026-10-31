import AppKit
import PercolatorClient
import PercolatorProtocol

/// What the menu bar helper's "Restart Daemon…" and "Quit Daemon…" ask first: both stop live terminals (they restart
/// with a new shell) and interrupt running agent turns. Pure, so the wording is testable.
struct DaemonActionPrompt: Equatable {
    enum Action: Equatable, Sendable { case restart, quit }

    let action: Action
    /// What the action would stop; nil when the daemon's work is unknown (not connected, or it can't report it).
    let work: LiveWork?

    init(action: Action, work: LiveWork?) {
        self.action = action
        self.work = work
    }

    /// The store's sessions are the daemon's work only while connected; after a drop they are stale. Under a version
    /// mismatch the daemon's own answer (`mismatch.details`) is what is known; with neither, the work is unknown.
    init(action: Action, sessions: [Session], connection: DaemonStore.Connection, mismatch: MismatchInfo?) {
        switch connection {
        case .connected:
            self.init(action: action, work: LiveWork.count(in: sessions))
        case .versionMismatch:
            self.init(action: action, work: RunningWorkMessage.work(mismatch?.details))
        case .connecting, .reconnecting, .blocked, .stopped:
            self.init(action: action, work: nil)
        }
    }

    var title: String {
        switch action {
        case .restart: String(localized: "Restart the daemon?")
        case .quit: String(localized: "Quit the daemon?")
        }
    }

    var confirmTitle: String {
        switch action {
        case .restart: String(localized: "Restart")
        case .quit: String(localized: "Quit")
        }
    }

    var cancelTitle: String { String(localized: "Cancel") }
    var confirmIdentifier: String { action == .restart ? "restart-daemon-confirm-restart" : "quit-daemon-confirm-quit" }
    var cancelIdentifier: String { action == .restart ? "restart-daemon-confirm-cancel" : "quit-daemon-confirm-cancel" }

    var message: String {
        let verb: RunningWorkMessage.Verb = action == .restart ? .restarting : .stopping
        let text = RunningWorkMessage.message(for: work, verb: verb)
        guard work == LiveWork(runningTerminals: 0, busyAgents: 0) else { return text }
        return switch action {
        case .restart: text + " " + String(localized: "Percolator reconnects once it is back.")
        case .quit: text + " " + String(localized: "Open Percolator to start it again.")
        }
    }
}

/// Shows a `DaemonActionPrompt` as a modal `NSAlert` (a MenuBarExtra window can't reliably host `.alert`). Returns
/// whether the person confirmed. Cancel is the default button (Return); the action is the destructive one. One alert
/// at a time: a second click while one is up answers no.
@MainActor
enum DaemonActionAlert {
    private static var isShowing = false

    static func confirm(_ prompt: DaemonActionPrompt) -> Bool {
        guard !isShowing else { return false }
        isShowing = true
        defer { isShowing = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        // The first button is the default (Return): Cancel, so a stray Return never restarts or quits.
        let cancel = alert.addButton(withTitle: prompt.cancelTitle)
        cancel.setAccessibilityIdentifier(prompt.cancelIdentifier)
        let confirm = alert.addButton(withTitle: prompt.confirmTitle)
        confirm.hasDestructiveAction = true
        confirm.setAccessibilityIdentifier(prompt.confirmIdentifier)
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// A failed request (the daemon refused it, or the connection dropped).
    static func showFailure(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The daemon didn't stop.")
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}
