import AppKit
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
    let model = MenuBarHelperModel(
        // A local daemon gates no stream on a session topic (#226).
        store: DaemonStore(connector: SocketConnector(socket: PercolatorHome.socket()), joinsTopics: false),
        effects: MenuBarHelperModel.Effects(
            confirm: DaemonActionAlert.confirm,
            showFailure: DaemonActionAlert.showFailure,
            // `NSApp.terminate` always exits 0: another status ends the process directly (the store is already stopped).
            terminate: { status in if status == 0 { NSApp.terminate(nil) } else { exit(status) } },
            parentPID: { getppid() },
            sleep: { try await Task.sleep(for: $0) }
        )
    )

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // The daemon owns this process's lifetime: macOS must not end it as an idle UI element.
        ProcessInfo.processInfo.disableAutomaticTermination("daemon-owned menu bar item")
        ProcessInfo.processInfo.disableSuddenTermination()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }
}
