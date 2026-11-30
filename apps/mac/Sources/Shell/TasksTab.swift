import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Tasks tab of one agent. Holds the agent's shared `AgentSession` (`AgentSessionRegistry`) while on screen, like `AgentTab`;
/// the window's `TasksModel` keeps the selection across tab switches.
struct TasksTab: View {
    let agentID: AgentID
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<AgentSession>?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `lease` is still nil.
        ZStack {
            Color.clear
            if let agentSession = lease?.session {
                TasksSurface(
                    session: agentSession, model: scene.tasksModel(for: agentID),
                    provider: host.store.providerInfo(for: host.store.provider(ofAgent: agentID)))
            }
        }
        .onAppear {
            guard lease == nil else { return }
            lease = SessionLease.acquire(agentID, from: host.agentSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }
}
