import AppKit
import PercolatorUI

/// Receives the URLs the system opens with this app (invitation links: `percolator://pair`, `percolator-dev` in
/// Debug). Handling them here rather than with `.onOpenURL` keeps SwiftUI from routing the event to a scene, which
/// can open a new main window (one with nothing up, so it would take the link over a window showing New Session).
/// Launched by a URL, the app takes it once launching finishes (`whenLaunched`), with or without a restored window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// URLs that arrived before the app model was attached (launch by URL).
    private var early: [URL] = []
    private var open: ((URL) -> Void)?
    private var didFinishLaunching = false
    /// The work `whenLaunched` was given before launch finished; `launchWorkTaken` keeps it to one.
    private var launchWork: (@MainActor () -> Void)?
    private var launchWorkTaken = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        SiriMenuField.remove()
        // Before any window exists, so the first frame is already dark (#1185).
        if LaunchOptions().forcesDarkAppearance { NSApp.appearance = NSAppearance(named: .darkAqua) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        // Quick Look files an earlier launch left (a crash skips the quit cleanup).
        AttachmentPreviewFiles.removeStale()
        let work = launchWork
        launchWork = nil
        work?()
    }

    /// Runs `work` once the app has finished launching (restored windows are up by then): at
    /// `applicationDidFinishLaunching`, or on the next main-actor turn when it has already passed (so a view or
    /// commands body can ask). Only the first call's work ever runs.
    func whenLaunched(_ work: @escaping @MainActor () -> Void) {
        guard !launchWorkTaken else { return }
        launchWorkTaken = true
        if didFinishLaunching { Task { work() } } else { launchWork = work }
    }

    /// Called at launch and by every window as it starts (idempotent): URLs go to `handler`, the early ones first.
    func attach(_ handler: @escaping (URL) -> Void) {
        guard open == nil else { return }
        open = handler
        let waiting = early
        early = []
        for url in waiting { handler(url) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AttachmentPreviewFiles.shared.removeAll()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let open { open(url) } else { early.append(url) }
        }
    }
}
