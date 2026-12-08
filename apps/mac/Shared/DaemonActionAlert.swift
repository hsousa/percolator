import AppKit
import PercolatorUI

/// Shows a `DaemonActionPrompt` as a modal `NSAlert` (a MenuBarExtra window can't reliably host `.alert`). Returns the
/// person's choice. The default button (Return) waits for idle agents (#494), or cancels while terminals may run (a drain
/// never waits for them); "now" (only while something may run) is the destructive one. One alert at a time: a second
/// click while one is up answers cancel.
@MainActor
enum DaemonActionAlert {
    private static var isShowing = false

    static func confirm(_ prompt: DaemonActionPrompt) -> DaemonActionPrompt.Choice {
        guard !isShowing else { return .cancel }
        isShowing = true
        defer { isShowing = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        // The first button is the default (Return): Cancel while terminals may run (`returnCancels`).
        var choices: [DaemonActionPrompt.Choice] = []
        func addCancel() {
            let cancel = alert.addButton(withTitle: prompt.cancelTitle)
            cancel.keyEquivalent = prompt.returnCancels ? "\r" : "\u{1b}"
            cancel.setAccessibilityIdentifier(prompt.cancelIdentifier)
            choices.append(.cancel)
        }
        if prompt.returnCancels { addCancel() }
        let confirm = alert.addButton(withTitle: prompt.confirmTitle)
        if prompt.returnCancels { confirm.keyEquivalent = "" }
        confirm.setAccessibilityIdentifier(prompt.confirmIdentifier)
        choices.append(.whenIdle)
        if let nowTitle = prompt.nowTitle {
            let now = alert.addButton(withTitle: nowTitle)
            now.hasDestructiveAction = true
            now.setAccessibilityIdentifier(prompt.nowIdentifier)
            choices.append(.now)
        }
        if !prompt.returnCancels { addCancel() }
        NSApp.activate()
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index] : .cancel
    }

    /// Cancel is the default (Return); Shut Down is the destructive one.
    static func confirmShutDown(_ prompt: SlotSimulatorShutdownPrompt) -> Bool {
        guard !isShowing else { return false }
        isShowing = true
        defer { isShowing = false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message ?? ""
        alert.addButton(withTitle: String(localized: "Cancel")).setAccessibilityIdentifier("sim-shutdown-cancel")
        let confirm = alert.addButton(withTitle: String(localized: "Shut Down"))
        confirm.hasDestructiveAction = true
        confirm.setAccessibilityIdentifier("sim-shutdown-confirm")
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func showSimulatorFailure(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The simulator request failed.")
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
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
