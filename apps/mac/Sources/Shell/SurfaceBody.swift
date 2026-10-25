import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The content of the selected tab. The agent, diff and terminal bodies are the real surfaces.
struct SurfaceBody: View {
    let surface: Surface?
    let session: Session
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        switch surface {
        case nil:
            ContentUnavailableView(
                "No Open Tabs", systemImage: "rectangle.dashed",
                description: Text("Press ⌘D for the diff or ⌘T for a terminal.")
            )
        case .agent(let id)?:
            AgentTab(
                agentID: id, activity: AgentActivity(agent: id, in: session), session: session, scene: scene, host: host
            )
                .id(id)
        case .diff?:
            DiffTab(session: session, scene: scene, host: host).id(session.id)
        case .terminal(let id)?:
            terminal(id)
        case .tasks(let id)?:
            TasksTab(agentID: id, scene: scene, host: host).id(id)
        case .unknown(let kind, _, _)?:
            ContentUnavailableView(
                "Unsupported Tab", systemImage: "questionmark.square.dashed",
                description: Text("This version of Percolator can't show a \(kind) tab.")
            )
        }
    }

    @ViewBuilder
    private func terminal(_ id: TerminalID) -> some View {
        if let info = session.terminals.first(where: { $0.id == id }) {
            TerminalTab(info: info, session: session, scene: scene, host: host).id(id)
        } else {
            ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
        }
    }
}

/// Holds the agent's shared `AgentSession` (`AgentSessionRegistry`) while the tab is on screen: every window showing
/// the agent uses the same session, and the last one to go stops it.
private struct AgentTab: View {
    let agentID: AgentID
    let activity: AgentActivity
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @State private var lease: SessionLease<AgentSession>?
    /// Decided once, when the tab appears: a later focus change must not re-trigger the restore.
    @State private var wantsFocus: Bool?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let agentSession = lease?.session {
                AgentSurfaceView(
                    session: agentSession, activity: activity, onReturn: { scene.returnConfirmation = agentID },
                    wantsFocus: wantsFocus ?? false,
                    onFocusGained: { [scene, session] in scene.setFocus(.agent(agentID), in: session) },
                    draft: scene.state.draft(for: agentID),
                    onDraftChange: { [scene] in scene.setDraft($0, for: agentID) },
                    limitAccountName: LimitBannerModel.accountName(for: activity.limit, in: host.store.accounts),
                    // Switching is offered only while the daemon would allow it (no agent has a Claude conversation).
                    accountChoices: LimitBannerModel.switchChoices(
                        accounts: host.store.accounts, current: session.accountID,
                        isLocked: AccountDisplay.isLocked(session)),
                    onSwitchAccount: { [scene, store = host.store, sessionID = session.id] id in
                        SessionAccountMenu.setAccount(id, for: sessionID, store: store, scene: scene)
                    },
                    onOpenURL: { [isUITesting = app.options.isUITesting] url in
                        // Under UI tests the page belongs to the test: never open a real browser.
                        guard AccountLoginFlow.opensInBrowser(url, isUITesting: isUITesting) else { return }
                        NSWorkspace.shared.open(url)
                    },
                    onOpenTasks: { [scene, store = host.store, sessionID = session.id] key in
                        // The session as it is when clicked, not as it was when this body ran.
                        Task {
                            guard let current = store.session(sessionID) else { return }
                            await WorkspaceActions(store: store, scene: scene).openTasks(agent: agentID, selecting: key, in: current)
                        }
                    }
                )
                .id(agentID)
            }
        }
        .onAppear {
            guard lease == nil else { return }
            if wantsFocus == nil { wantsFocus = scene.hasFocus(.agent(agentID), in: session) }
            lease = SessionLease.acquire(agentID, from: host.agentSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }
}
