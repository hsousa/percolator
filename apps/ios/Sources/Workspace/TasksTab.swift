import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Tasks tab of one agent (#926, the Mac's twin): holds the agent's shared `AgentSession` while on screen, like
/// `AgentTab`; the scene's `TasksModel` (`SceneViewMemory.tasks(for:)`) keeps the selection across tab switches.
/// Keyed by the caller on scope + agent: another agent's tab is a new lease.
struct TasksTab: View {
    let agentID: AgentID
    let scope: HostScope
    let model: TasksModel
    @State private var lease: SessionLease<AgentSession>?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `lease` is still nil.
        ZStack {
            Color.clear
            if let agentSession = lease?.session {
                TasksSurface(
                    session: agentSession, model: model,
                    provider: scope.store.providerInfo(for: scope.store.provider(ofAgent: agentID)))
            }
        }
        // In a window, never `onAppear`/`onDisappear` (#1280: the stray disappear left the tab blank on screen).
        .whileInWindow { attached in
            if attached {
                guard lease == nil else { return }
                lease = SessionLease.acquire(agentID, from: scope.agentSessions)
            } else {
                guard let held = lease else { return }
                lease = nil
                held.release()
            }
        }
    }
}
