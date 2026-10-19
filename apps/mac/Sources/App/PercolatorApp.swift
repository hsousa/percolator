import AppKit
import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()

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
                .tint(.percolatorCrimson)
                .task { model.start() }
        }
        .defaultSize(width: 1100, height: 720)
        .commands { SessionCommands(app: model) }

        Settings {
            SettingsView()
                .environment(model)
                .tint(.percolatorCrimson)
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
