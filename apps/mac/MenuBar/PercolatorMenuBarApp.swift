import AppKit
import os
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The menu bar helper (#110): `percolatord` runs it while it runs, so the item is the daemon. Exec'd directly by the
/// daemon (not through Launch Services), so it sets its own accessory policy. Its own store on This Mac's socket.
@main
struct PercolatorMenuBarApp: App {
    @NSApplicationDelegateAdaptor private var delegate: MenuBarHelperDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: delegate.model, opener: AppOpener())
        } label: {
            MenuBarLabel(attention: delegate.model.attention)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the model and starts it at launch: a MenuBarExtra's label or content may not appear (or run a `.task`)
/// before the menu is first opened, and the helper must connect, and watch for its daemon, from the start.
@MainActor
final class MenuBarHelperDelegate: NSObject, NSApplicationDelegate {
    private static let notifications = HelperNotifications(opener: AppOpener())
    /// Error level: persisted, so a mismatch that outlives a replace (a build bug) is visible afterwards (#1165).
    private static let logger = Logger(subsystem: "dev.percolator.menubar", category: "connection")

    let model = MenuBarHelperModel(
        // A local daemon gates no stream on a session topic (#226).
        store: DaemonStore(connector: MenuBarHelperDelegate.connector(), joinsTopics: false),
        effects: MenuBarHelperModel.Effects(
            confirm: DaemonActionAlert.confirm,
            showFailure: DaemonActionAlert.showFailure,
            terminate: { NSApp.terminate(nil) },
            parentPID: { getppid() },
            sleep: { try await Task.sleep(for: $0) },
            notify: { MenuBarHelperDelegate.notifications.post($0) },
            retract: { MenuBarHelperDelegate.notifications.retract($0) },
            loadEpisodes: HelperNotifications.loadEpisodes, saveEpisodes: HelperNotifications.saveEpisodes,
            logMismatch: { MenuBarHelperDelegate.logger.error("daemon version mismatch: \($0, privacy: .public)") },
            confirmShutDown: DaemonActionAlert.confirmShutDown,
            showSimulatorFailure: DaemonActionAlert.showSimulatorFailure
        )
    )

    /// Only the LaunchAgent's daemon runs the helper, so its rendezvous is the socket's daemon (ADR 0005), unless
    /// `PERCOLATOR_HOME` points the socket elsewhere.
    static func connector() -> SocketConnector {
        let ownDaemon = (ProcessInfo.processInfo.environment["PERCOLATOR_HOME"] ?? "").isEmpty
        let fetch: @Sendable (String) async -> String? = { nonce in await PersonTicketFetcher.fetch(nonce: nonce) }
        return SocketConnector(socket: PercolatorHome.socket(), personTicket: ownDaemon ? fetch : nil)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        SiriMenuField.remove()
        NSApp.setActivationPolicy(.accessory)
        // The daemon owns this process's lifetime: macOS must not end it as an idle UI element.
        ProcessInfo.processInfo.disableAutomaticTermination("daemon-owned menu bar item")
        ProcessInfo.processInfo.disableSuddenTermination()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.notifications.activate()
        model.start()
    }
}
