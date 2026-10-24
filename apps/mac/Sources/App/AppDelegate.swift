import AppKit

/// Receives the URLs the system opens with this app (invitation links: `percolator://pair`, `percolator-dev` in
/// Debug). Handling them here rather than with `.onOpenURL` keeps SwiftUI from routing the event to a scene, which
/// can open a new main window (one with nothing up, so it would take the link over a window showing New Session).
/// Launched by a URL, the app opens its window as usual and that window takes the link.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// URLs that arrived before the app model was attached (launch by URL).
    private var early: [URL] = []
    private var open: ((URL) -> Void)?

    /// Called by every window as it starts (idempotent): URLs go to `handler`, the early ones first.
    func attach(_ handler: @escaping (URL) -> Void) {
        guard open == nil else { return }
        open = handler
        let waiting = early
        early = []
        for url in waiting { handler(url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let open { open(url) } else { early.append(url) }
        }
    }
}
