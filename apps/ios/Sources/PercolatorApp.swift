import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @Environment(\.scenePhase) private var scenePhase
    /// Owns the model (made at launch, scene or not: #1130) and takes APNs' answers (#1128).
    @UIApplicationDelegateAdaptor private var delegate: PushAppDelegate

    var body: some Scene {
        WindowGroup {
            RootView(model: delegate.model)
        }
        .onChange(of: scenePhase) { _, phase in delegate.model.scenePhaseChanged(to: phase) }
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
                .environment(model.videoGrace)
        case .unavailable(let reason):
            ContentUnavailableView {
                Label("Percolator can't open its storage", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(reason)
            }
            .emptyStateFill()
            .accessibilityIdentifier("storage.unavailable")
        }
    }
}
