import AppKit
import PercolatorClient
import PercolatorProtocol

/// What the menu bar's "Restart Daemon" asks before it restarts This Mac's daemon: a restart stops live terminals
/// (they restart with a new shell) and interrupts running agent turns. Pure, so the wording is testable.
struct RestartDaemonPrompt: Equatable {
    /// What a restart would stop; nil when the daemon's work is unknown (not connected, or it can't report it).
    let work: LiveWork?

    init(work: LiveWork?) {
        self.work = work
    }

    /// The store's sessions are the daemon's work only while connected; after a drop they are stale. Under a version
    /// mismatch the daemon's own answer (`mismatch.details`) is what is known; with neither, the work is unknown.
    init(sessions: [Session], connection: DaemonStore.Connection, mismatch: MismatchInfo?) {
        switch connection {
        case .connected:
            self.init(work: LiveWork.count(in: sessions))
        case .versionMismatch:
            self.init(work: RunningWorkMessage.work(mismatch?.details))
        case .connecting, .reconnecting, .blocked:
            self.init(work: nil)
        }
    }

    var title: String { String(localized: "Restart the daemon?") }
    var confirmTitle: String { String(localized: "Restart") }
    var cancelTitle: String { String(localized: "Cancel") }

    var message: String {
        let text = RunningWorkMessage.message(for: work, verb: .restarting)
        if work == LiveWork(runningTerminals: 0, busyAgents: 0) {
            return text + " " + String(localized: "Percolator reconnects once it is back.")
        }
        return text
    }
}

/// Shows a `RestartDaemonPrompt` as an alert. A MenuBarExtra window can't reliably host `.alert`, so this is an
/// `NSAlert` run modally. Returns whether the person chose Restart. Cancel is the default button (Return); Restart is
/// the destructive one.
@MainActor
enum RestartDaemonAlert {
    /// One alert at a time: a second Restart click while one is up doesn't stack another (it answers no).
    private static var isShowing = false

    static func confirm(_ prompt: RestartDaemonPrompt) -> Bool {
        guard !isShowing else { return false }
        isShowing = true
        defer { isShowing = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        // The first button is the default (Return): Cancel, so a stray Return never restarts.
        let cancel = alert.addButton(withTitle: prompt.cancelTitle)
        cancel.setAccessibilityIdentifier("restart-daemon-confirm-cancel")
        let restart = alert.addButton(withTitle: prompt.confirmTitle)
        restart.hasDestructiveAction = true
        restart.setAccessibilityIdentifier("restart-daemon-confirm-restart")
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }
}
