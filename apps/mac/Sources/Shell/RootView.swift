import PercolatorClient
import PercolatorProtocol
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @SceneStorage("windowState") private var storedState = ""
    @State private var scene = SceneModel()

    var body: some View {
        NavigationSplitView {
            SidebarView(scene: scene)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 400)
        } detail: {
            DetailView(scene: scene)
        }
        .task {
            var sessions: [Session]?
            if case .connected = app.store.connection { sessions = app.store.sessions }
            scene.restore(from: storedState, reconcilingWith: sessions)
        }
        .background { SceneSideEffects(scene: scene, store: app.store, storedState: $storedState) }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { scene.errorMessage = nil }
        } message: {
            Text(scene.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { scene.errorMessage != nil }, set: { if !$0 { scene.errorMessage = nil } })
    }
}

/// `onChange` side effects in their own view, so the dependencies they read don't re-run `RootView`'s body.
private struct SceneSideEffects: View {
    let scene: SceneModel
    let store: DaemonStore
    @Binding var storedState: String

    var body: some View {
        Color.clear
            .onChange(of: scene.encoded) { _, encoded in storedState = encoded }
            .onChange(of: store.connection, initial: true) { _, connection in
                if case .connected = connection { scene.reconcile(with: store.sessions) }
            }
    }
}
