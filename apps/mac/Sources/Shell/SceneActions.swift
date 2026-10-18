import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What the menu commands can do in a window. The focused value is the window's `SceneModel` (a reference type, so it
/// doesn't change every body evaluation); `SessionCommands` builds this on demand, and each action resolves the
/// selected session when it runs.
@MainActor
struct SceneActions {
    let scene: SceneModel
    let store: DaemonStore

    var hasSession: Bool { scene.selectedSessionID != nil }

    private var workspace: WorkspaceActions { WorkspaceActions(store: store, scene: scene) }
    private var current: Session? { scene.selectedSession(in: store) }

    func newSession() {
        scene.newSessionProject = current?.projectID ?? store.projects.first?.id
    }

    func newTerminal() {
        guard let session = current else { return }
        Task { await workspace.openTerminal(in: session) }
    }

    func openAgentInTerminal() {
        guard let session = current, let agent = session.agents.first else { return }
        Task { await workspace.openAgentInTerminal(agent.id, in: session) }
    }

    func toggleBottom() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.bottomCollapsed
        Task { await workspace.setCollapsed(.bottom, collapsed, in: session) }
    }

    func toggleInspector() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.sideCollapsed
        Task { await workspace.setCollapsed(.side, collapsed, in: session) }
    }

    func openDiff() {
        guard let session = current else { return }
        Task { await workspace.openDiff(in: session) }
    }

    func cycleTab(_ step: Int) {
        guard let session = current else { return }
        scene.cycleMainTab(step, in: session)
    }

    func switchToRecent(_ index: Int) {
        let order = SidebarModel(projects: store.projects, sessions: store.sessions).quickSwitchOrder
        if order.indices.contains(index) { scene.selectedSessionID = order[index] }
    }
}

extension FocusedValues {
    /// The focused window's model; nil when no window is focused.
    @Entry var sceneModel: SceneModel?
}
