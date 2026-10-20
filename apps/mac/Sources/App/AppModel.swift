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
    /// How many agents (and terminals) keep following after their tab goes away, so switching back among recent
    /// sessions finds the conversation or terminal already loaded.
    static let warmSessions = 8
    let options: LaunchOptions
    let store: DaemonStore
    let trust: TrustCenter
    /// One `AgentSession` per agent, shared by every window showing it.
    let agentSessions: AgentSessionRegistry
    let diffSessions: DiffSessionRegistry
    /// One `TerminalSession` per terminal, shared by every window showing it.
    let terminalSessions: TerminalSessionRegistry
    /// Posts notifications for sessions that need you, and clears unread for what a window is showing.
    let notifications: NotificationController
    /// Opens a window when none is left (captured by the menu bar label, which always exists).
    var openWindow: OpenWindowAction?
    /// Window -> the session it shows while it is the active window.
    private let viewing = ViewingWindows()
    var viewingSessions: Set<SessionID> { viewing.sessions }
    /// The system notification centre with this app as its delegate; nil under UI tests and hosted unit tests.
    private(set) var systemNotifications: UserNotificationCenter?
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
        agentSessions = AgentSessionRegistry(store: store, warmCapacity: Self.warmSessions)
        diffSessions = DiffSessionRegistry(store: store)
        terminalSessions = TerminalSessionRegistry(store: store, warmCapacity: Self.warmSessions)
        let store = self.store
        let viewing = self.viewing
        notifications = NotificationController(
            projects: { store.projects },
            viewing: { viewing.sessions },
            markSeen: { id in _ = try? await store.markSeen(id) }
        )
        // The delegate is set at launch, not in `start()` (a window's `.task`): a click on a notification
        // that launched the app arrives right after launch and is lost without one. The real centre only
        // outside UI tests: no permission prompt, and nothing posted, under the harness.
        if options.connectsToDaemon, !options.isUITesting {
            let center = UserNotificationCenter(onOpen: { [weak self] id in self?.showSession(id) })
            systemNotifications = center
            notifications.useCenter(center)
        }
    }

    /// Set once `start()` has registered and connected; every window asks, only the first one acts.
    private(set) var hasStarted = false

    /// Registers the agent and connects, once per app launch (each window's `.task` calls this).
    func start() {
        guard !hasStarted, options.connectsToDaemon else { return }
        hasStarted = true
        launcher?.ensureRegistered()
        store.start()
        notifications.observe(store)
    }

    /// A notification was clicked: show its session in the active window (opening one if every window was closed).
    func showSession(_ id: SessionID) {
        requestSelection(id)
        if let openWindow { bringWindowToFront(openWindow: openWindow) } else { NSApp.activate() }
    }

    func isViewing(_ id: SessionID) -> Bool { viewingSessions.contains(id) }

    /// A window reports the session it is showing while it is the active window (nil when it isn't, or shows none).
    func setViewing(_ window: UUID, _ session: SessionID?) {
        viewing.set(window, session)
        Task { await notifications.viewingChanged(store.sessionsByID) }
    }

    /// The person chose to replace a daemon another copy of the app owns (the banner's "Replace" button).
    func replaceDaemon() async {
        await launcher?.restart()
    }

    /// The menu bar's "Restart Daemon": restarts the running daemon in place; the connection reconnects by itself.
    func restartDaemon() async {
        await launcher?.kickstart()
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

/// Which session each window is showing, shared with the notification controller (which is built before `AppModel`'s
/// initialiser can capture `self`).
@MainActor
final class ViewingWindows {
    private var sessionByWindow: [UUID: SessionID] = [:]
    var sessions: Set<SessionID> { Set(sessionByWindow.values) }
    func set(_ window: UUID, _ session: SessionID?) { sessionByWindow[window] = session }
}
