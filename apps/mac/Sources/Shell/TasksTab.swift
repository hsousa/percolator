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

    private var agentProvider: ProviderID? { ProviderDisplay.provider(ofAgent: agentID, in: host.store.sessions) }

    private var providerInfo: ProviderInfo? { host.store.providerInfo(for: agentProvider) }

    @ViewBuilder
    private func content(_ agentSession: AgentSession) -> some View {
        switch TasksGating.tabContent(provider: providerInfo) {
        case .list:
            TasksView(
                session: agentSession, model: scene.tasksModel(for: agentID),
                providerName: ProviderDisplay.name(for: providerInfo))
        case .unavailable(let name):
            // A tab restored from before the provider was known to lack background tasks: closable like any tab.
            ContentUnavailableView {
                Label { Text("No background tasks") } icon: { Image(systemName: "list.bullet.rectangle") }
            } description: {
                Text("Background tasks aren't available for \(name).")
            }
            .accessibilityIdentifier("tasks-unavailable")
        }
    }

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `lease` is still nil.
        ZStack {
            Color.clear
            if let agentSession = lease?.session {
                content(agentSession)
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
