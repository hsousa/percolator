import AppKit
import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// App-wide state shared by every window: the launch options and the one daemon store. Trust and the LaunchAgent
/// launcher and the shared agent sessions live here too.
@MainActor @Observable
final class AppModel {
    let options: LaunchOptions
    let store: DaemonStore
    let trust: TrustCenter
    /// One `AgentSession` per agent, shared by every window showing it.
    let agentSessions: AgentSessionRegistry
    let diffSessions: DiffSessionRegistry
    /// nil under `-SkipDaemonRegistration`.
    let launcher: DaemonLauncher?
    var launchState: DaemonLauncher.State? { launcher?.state }

    /// `service` and `connector` default to the real LaunchAgent and the daemon's socket; tests pass fakes.
    init(
        options: LaunchOptions = LaunchOptions(),
        service: (any ServiceRegistration)? = nil,
        connector: (any DaemonConnecting)? = nil
    ) {
        self.options = options
        let launcher = options.registersDaemon ? (service.map { DaemonLauncher(service: $0) } ?? DaemonLauncher()) : nil
        self.launcher = launcher
        store = DaemonStore(
            connector: connector ?? SocketConnector(socket: PercolatorHome.socket()),
            onVersionMismatch: { await launcher?.restart() }
        )
        trust = TrustCenter(store: store)
        agentSessions = AgentSessionRegistry(store: store)
        diffSessions = DiffSessionRegistry(store: store)
    }

    /// Set once `start()` has registered and connected; every window asks, only the first one acts.
    private(set) var hasStarted = false

    /// Registers the agent and connects, once per app launch (each window's `.task` calls this).
    func start() {
        guard !hasStarted, options.connectsToDaemon else { return }
        hasStarted = true
        launcher?.ensureRegistered()
        store.start()
    }

    /// The person chose to replace a daemon another copy of the app owns (the banner's "Replace" button).
    func replaceDaemon() async {
        await launcher?.restart()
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
