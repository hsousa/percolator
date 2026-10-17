import AppKit
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// App-wide state shared by every window: the launch options and the one daemon store. Trust and the LaunchAgent
/// launcher live here too.
@MainActor @Observable
final class AppModel {
    let options: LaunchOptions
    let store: DaemonStore
    let trust: TrustCenter
    /// nil under `-SkipDaemonRegistration`.
    let launcher: DaemonLauncher?
    var launchState: DaemonLauncher.State? { launcher?.state }

    init(options: LaunchOptions = LaunchOptions()) {
        self.options = options
        let launcher = options.skipDaemonRegistration ? nil : DaemonLauncher()
        self.launcher = launcher
        store = DaemonStore(
            connector: SocketConnector(socket: PercolatorHome.socket()),
            onVersionMismatch: { await launcher?.restart() }
        )
        trust = TrustCenter(store: store)
    }

    func start() {
        launcher?.ensureRegistered()
        store.start()
    }

    /// Re-reads the agent's status when the app becomes active, so approving in System Settings shows. Never
    /// registers: a person who turned the agent off in Login Items keeps it off.
    func refreshLaunchState() {
        launcher?.refreshStatus()
    }

    /// A session the menu bar extra asked to show; the active window takes it.
    private(set) var pendingSelection: SessionID?

    /// Everything the menu bar extra and the Dock badge summarise.
    var summary: SidebarModel { SidebarModel(projects: store.projects, sessions: store.sessions) }

    func requestSelection(_ id: SessionID) { pendingSelection = id }

    /// One-shot: the first window to take it wins.
    func takePendingSelection() -> SessionID? {
        defer { pendingSelection = nil }
        return pendingSelection
    }

    /// Activates the app and shows a window, opening one if every window was closed.
    func bringWindowToFront(openWindow: OpenWindowAction) {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }

    func updateDockBadge() {
        let waiting = summary.waitingCount
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
    }
}
