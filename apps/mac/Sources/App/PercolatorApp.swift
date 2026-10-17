import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .tint(.percolatorCrimson)
                .task { model.start() }
        }
        .defaultSize(width: 1100, height: 720)
        .commands { SessionCommands() }
    }
}
