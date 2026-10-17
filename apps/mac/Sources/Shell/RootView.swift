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
        .focusedSceneValue(\.sceneActions, actions)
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
    }

    /// Resolves the session when an action runs, so this body doesn't re-run on every session change.
    private var actions: SceneActions {
        let store = app.store
        let scene = scene
        let workspace = WorkspaceActions(store: store, scene: scene)
        func current() -> Session? { scene.selectedSession(in: store) }
        return SceneActions(
            hasSession: scene.selectedSessionID != nil,
            newSession: { scene.newSessionProject = current()?.projectID ?? store.projects.first?.id },
            newTerminal: { if let session = current() { Task { await workspace.openTerminal(in: session) } } },
            toggleBottom: {
                if let session = current() {
                    let collapsed = !session.effectiveLayout.bottomCollapsed
                    Task { await workspace.setCollapsed(.bottom, collapsed, in: session) }
                }
            },
            toggleInspector: {
                if let session = current() {
                    let collapsed = !session.effectiveLayout.sideCollapsed
                    Task { await workspace.setCollapsed(.side, collapsed, in: session) }
                }
            },
            openDiff: { if let session = current() { Task { await workspace.openDiff(in: session) } } },
            cycleTab: { step in if let session = current() { scene.cycleMainTab(step, in: session) } },
            switchToRecent: { index in
                let order = SidebarModel(projects: store.projects, sessions: store.sessions).quickSwitchOrder
                if order.indices.contains(index) { scene.selectedSessionID = order[index] }
            }
        )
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
            .onChange(of: appearsActive) { _, active in if active { Task { await app.trust.refreshAll() } } }
            .onChange(of: app.pendingSelection, initial: true) { consumePendingSelection() }
            .onChange(of: appearsActive) { consumePendingSelection() }
            .onChange(of: appearsActive) { _, active in if active { app.refreshLaunchState() } }
    }

    private func consumePendingSelection() {
        guard appearsActive, let id = app.takePendingSelection() else { return }
        scene.selectedSessionID = id
    }
}
