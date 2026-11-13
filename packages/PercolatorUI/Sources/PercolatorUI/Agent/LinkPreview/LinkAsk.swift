#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Presents a `LinkAskPrompt` (#521): Cancel first and on Escape, Open with no key equivalent (Return does nothing), so a
/// link only leaves Percolator on a deliberate click.
@MainActor public enum LinkAsk {
    /// The app that claims `url` on this device; nil when none or unknown (iOS doesn't say).
    public static func appName(toOpen url: URL) -> String? {
        #if os(macOS)
        NSWorkspace.shared.urlForApplication(toOpen: url).map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) }
        #else
        nil
        #endif
    }

    /// True when the person chose Open.
    public static func confirm(_ prompt: LinkAskPrompt) async -> Bool {
        let cancel = String(localized: "Cancel", bundle: #bundle)
        let open = String(localized: "Open", bundle: #bundle)
        let message = "\(prompt.destination)\n\n\(prompt.detail)"
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = message
        alert.addButton(withTitle: cancel).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: open).keyEquivalent = ""
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        return response == .alertSecondButtonReturn
        #else
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.compactMap(\.keyWindow).first?.rootViewController else { return false }
        while let presented = top.presentedViewController { top = presented }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: prompt.title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in continuation.resume(returning: false) })
            alert.addAction(UIAlertAction(title: open, style: .default) { _ in continuation.resume(returning: true) })
            top.present(alert, animated: true)
        }
        #endif
    }
}
