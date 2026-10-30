import AppKit
import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    /// Registered at launch. Without `NSQuitAlwaysKeepsWindows`, macOS's default ("Close windows when quitting an app")
    /// closes the windows before quitting and `@SceneStorage` restores nothing after ⌘Q.
    static var registeredDefaults: [String: Any] { ["NSQuitAlwaysKeepsWindows": true] }

    init() {
        UserDefaults.standard.register(defaults: Self.registeredDefaults)
        // Automatic window tabbing would claim ⇧⌘[ / ⇧⌘] for "Show Previous/Next Tab".
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .environment(\.messageActionContext, MessageActionContext(reader: model.messageReader))
                .task {
                    model.start()
                    // Invitation links (`CFBundleURLTypes`) come through the delegate, never opening a window; the
                    // active window shows Add Host with one (`AppModel.pendingInvitation`). Never connects.
                    appDelegate.attach { [model] url in model.openURL(url) }
                }
        }
        .defaultSize(width: 1100, height: 720)
        // An opened link is the delegate's (`AppDelegate`); without this SwiftUI opens another main window for it.
        .handlesExternalEvents(matching: [])
        .commands { SessionCommands(app: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
