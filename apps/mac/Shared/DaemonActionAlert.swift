import AppKit
import PercolatorUI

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
