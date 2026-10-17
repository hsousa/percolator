import AppKit
import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()

    init() {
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

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}
