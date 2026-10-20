import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The content of the selected tab. The agent, diff and terminal bodies are the real surfaces.
struct SurfaceBody: View {
    @Environment(AppModel.self) private var app
    let surface: Surface?
    let session: Session
    let scene: SceneModel

    var body: some View {
        switch surface {
        case nil:
            ContentUnavailableView(
                "No Open Tabs", systemImage: "rectangle.dashed",
                description: Text("Press ⌘D for the diff or ⌘T for a terminal.")
            )
        case .agent(let id)?:
            AgentTab(agentID: id, activity: AgentActivity(agent: id, in: session), session: session, scene: scene)
                .id(id)
        case .diff?:
            DiffTab(session: session, scene: scene).id(session.id)
        case .terminal(let id)?:
            terminal(id)
        case .unknown(let kind, _)?:
            ContentUnavailableView(
                "Unsupported Tab", systemImage: "questionmark.square.dashed",
                description: Text("This version of Percolator can't show a \(kind) tab.")
            )
        }
    }

    @ViewBuilder
    private func terminal(_ id: TerminalID) -> some View {
        if let info = session.terminals.first(where: { $0.id == id }) {
            TerminalTab(info: info, session: session, scene: scene).id(id)
        } else {
            ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
        }
    }
}

/// Holds the agent's shared `AgentSession` (`AgentSessionRegistry`) while the tab is on screen: every window showing
/// the agent uses the same session, and the last one to go stops it.
private struct AgentTab: View {
    @Environment(AppModel.self) private var app
    let agentID: AgentID
    let activity: AgentActivity
    let session: Session
    let scene: SceneModel
    @State private var agentSession: AgentSession?
    /// Decided once, when the tab appears: a later focus change must not re-trigger the restore.
    @State private var wantsFocus: Bool?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let agentSession {
                AgentSurfaceView(
                    session: agentSession, activity: activity, onReturn: { scene.returnConfirmation = agentID },
                    wantsFocus: wantsFocus ?? false,
                    onFocusGained: { [scene, session] in scene.setFocus(.agent(agentID), in: session) }
                )
            }
        }
        .onAppear {
            guard agentSession == nil else { return }
            if wantsFocus == nil { wantsFocus = scene.hasFocus(.agent(agentID), in: session) }
            agentSession = app.agentSessions.acquire(agentID)
        }
        .onDisappear {
            guard agentSession != nil else { return }
            agentSession = nil
            app.agentSessions.release(agentID)
        }
    }
}
