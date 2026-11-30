import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    /// APNs answers only through the app delegate (#1128).
    @UIApplicationDelegateAdaptor private var delegate: PushAppDelegate

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onAppear { delegate.push = model.push }
        }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(to: phase) }
        // The registry's key commands (#1082): ⌘K and the rest, per the focused scene.
        .commands { SceneCommands() }
    }
}

struct RootView: View {
    let model: AppModel

    var body: some View {
        switch model.phase {
        case .ready(let hosts, let flavor):
            ShellView(app: model, hosts: hosts, flavor: flavor)
                // Text motion (#233, #987) off under `-UITesting`, as on the Mac: rows draw as laid out at once.
                .environment(\.textMotion, !model.isUITesting)
        case .unavailable(let reason):
            ContentUnavailableView {
                Label("Percolator can't open its storage", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(reason)
            }
            .accessibilityIdentifier("storage.unavailable")
        }
    }
}
