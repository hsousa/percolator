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
        .safeAreaInset(edge: .top, spacing: 0) { ConnectionBanner() }
        .sheet(item: Binding(get: { scene.trustReview }, set: { scene.trustReview = $0 })) { review in
            TrustReviewSheet(
                status: review.status, changedWhileReviewing: review.changedWhileReviewing, scene: scene
            )
        }
        .focusedSceneValue(\.sceneModel, scene)
        .task {
            var sessions: [Session]?
            if case .connected = app.store.connection { sessions = app.store.sessions }
            scene.restore(from: storedState, reconcilingWith: sessions)
        }
        .background { SceneSideEffects(scene: scene, app: app, storedState: $storedState) }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { scene.errorMessage = nil }
        } message: {
            Text(scene.errorMessage ?? "")
        }
        .alert("Stop the running turn?", isPresented: handoffBinding) {
            Button("Open in Terminal", role: .destructive) {
                guard let agent = scene.handoffConfirmation,
                      let session = app.store.sessions.first(where: { $0.agents.contains { $0.id == agent } })
                else { return }
                scene.handoffConfirmation = nil
                let actions = WorkspaceActions(store: app.store, scene: scene)
                Task { await actions.openAgentInTerminal(agent, interrupt: true, in: session) }
            }
            .accessibilityIdentifier("handoff-confirm")
            Button("Cancel", role: .cancel) { scene.handoffConfirmation = nil }
        } message: {
            Text("The agent is working. Handing off ends its turn; the conversation continues in the terminal.")
        }
        .alert("Return to the rendered view?", isPresented: returnBinding) {
            Button("Return") {
                guard let agent = scene.returnConfirmation else { return }
                scene.returnConfirmation = nil
                let actions = WorkspaceActions(store: app.store, scene: scene)
                Task { await actions.returnToRendered(agent) }
            }
            .accessibilityIdentifier("return-confirm")
            Button("Cancel", role: .cancel) { scene.returnConfirmation = nil }
        } message: {
            Text("This ends the Claude session running in the terminal.")
        }
    }

    private var handoffBinding: Binding<Bool> {
        Binding(get: { scene.handoffConfirmation != nil }, set: { if !$0 { scene.handoffConfirmation = nil } })
    }

    private var returnBinding: Binding<Bool> {
        Binding(get: { scene.returnConfirmation != nil }, set: { if !$0 { scene.returnConfirmation = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { scene.errorMessage != nil }, set: { if !$0 { scene.errorMessage = nil } })
    }
}

/// `onChange` side effects in their own view, so the dependencies they read don't re-run `RootView`'s body.
private struct SceneSideEffects: View {
    let scene: SceneModel
    let app: AppModel
    @Binding var storedState: String
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Color.clear
            .onChange(of: scene.encoded) { _, encoded in storedState = encoded }
            .onChange(of: app.store.connection, initial: true) { _, connection in
                if case .connected = connection {
                    scene.reconcile(with: app.store.sessions)
                    Task { await app.trust.refreshAll() }
                }
            }
            .onChange(of: scene.selectedSessionID) { _, id in
                // The connection change covers the first read; here only the newly selected session's project.
                if let project = id.flatMap({ app.store.session($0)?.projectID }) {
                    Task { await app.trust.refresh(project) }
                }
            }
            .onChange(of: appearsActive) { _, active in
                guard active else { return }
                Task { await app.trust.refreshAll() }
                app.refreshLaunchState()
                consumePendingSelection()
            }
            .onChange(of: app.pendingSelection, initial: true) { consumePendingSelection() }
            .onChange(of: viewingKey, initial: true) { _, key in
                app.setViewing(scene.id, key.active ? key.session : nil)
            }
            .onDisappear { app.setViewing(scene.id, nil) }
    }

    private var viewingKey: ViewingKey { ViewingKey(active: appearsActive, session: scene.selectedSessionID) }

    private func consumePendingSelection() {
        guard appearsActive, let id = app.takePendingSelection() else { return }
        scene.selectedSessionID = id
    }
}

private struct ViewingKey: Equatable {
    let active: Bool
    let session: SessionID?
}
