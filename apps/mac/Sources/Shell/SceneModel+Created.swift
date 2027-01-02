import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Opening the sessions New Session and Fork Session make, the agents New Agent adds (#1454) and the projects Add Project adds.
extension SceneModel {
    /// New Session on `host` listed `session`, before the create's answer: open it now (#946).
    func didList(_ session: Session, on host: HostRef) {
        guard selectedHost == host else { return }
        openedWhenListed.insert(session.id)
        selectedSessionID = session.id
    }

    /// New Session made `created`: select it, unless `didList` already did (the person may have moved on since); if its
    /// first prompt couldn't start, seed the prompt into its agent's draft and say why above the composer. The session
    /// is kept either way.
    func didCreate(_ created: CreatedSession, prompt: String?) {
        if openedWhenListed.remove(created.session.id) == nil { selectedSessionID = created.session.id }
        showStartError(of: created, prompt: prompt)
    }

    /// The first prompt couldn't start: back into its agent's draft, with why above the composer.
    private func showStartError(of created: CreatedSession, prompt: String?) {
        guard let error = created.promptError, let agent = created.agentID else { return }
        if let prompt { seedDraft(prompt, for: agent) }
        startErrors[agent] = ErrorMessage.text(for: error)
    }

    /// New Agent on `host` listed `agent` in `session`, its tab last in main: shown and focused, in `region` when Open… named
    /// another (moved there).
    func didList(_ agent: AgentID, in session: Session, region: LayoutRegion?, on host: HostRef, store: DaemonStore) async {
        guard selectedHost == host else { return }
        let surface = Surface.agent(agent)
        select(surface, in: session)
        guard let region, region != .main else { return }
        await WorkspaceActions(store: store, scene: self).moveTab(surface, to: region, before: nil, in: session)
    }

    /// New Agent on `host` made `created`: its tab is open already (`didList`); only a failed start shows.
    func didCreateAgent(_ created: CreatedSession, prompt: String?, on host: HostRef) {
        guard selectedHost == host else { return }
        showStartError(of: created, prompt: prompt)
    }

    /// New Session on `host` made `created`: opened like a created session only while the window still shows that host, so
    /// a late answer never selects another host's session in this window (#267). `inBackground`: never opened; a prompt that
    /// couldn't start is kept and said in the window's alert too, whichever host it shows by then.
    func didCreate(_ created: CreatedSession, prompt: String?, on host: HostRef, inBackground: Bool = false) {
        if inBackground {
            showStartError(of: created, prompt: prompt)
            if let error = created.promptError { errorMessage = ErrorMessage.text(for: error) }
            return
        }
        guard selectedHost == host else { return }
        didCreate(created, prompt: prompt)
    }

    /// A project the Add Project step added (or showed): selected, and joined to `group` (opened, at its end) when the
    /// step came from a group's menu. The mirror may not list the new project yet, so the op is built directly (the
    /// daemon clamps the index). A group removed meanwhile just shows the project.
    func projectAdded(_ project: Project, into group: GroupID?, store: DaemonStore) {
        show(project: project, layout: store.sidebar, projects: store.projects)
        join(project, to: group, store: store)
    }

    /// The group half of `projectAdded`, alone for a clone that ended after its palette closed (#1726).
    func join(_ project: Project, to group: GroupID?, store: DaemonStore) {
        guard let group else { return }
        let ops = MoveToGroupMenu.opsAdding(project.id, to: group, in: store.sidebar)
        guard !ops.isEmpty else { return }
        // Open now: `show(project:)` ran before the move lands, so it can't expand a group the project isn't in yet.
        withAnimation(Motion.toggle(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            state.setGroup(group, collapsed: false)
        }
        Task {
            do { _ = try await store.applySidebar(ops) } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}

/// Tabs this window just opened.
extension SceneModel {
    /// A terminal was opened but the daemon's layout with its tab has not arrived: record it as selected and
    /// focused now, so it already wants focus when the panel un-collapses and `TerminalTab` appears. Both are
    /// validated on read.
    func willOpenTerminal(_ id: TerminalID, in session: Session) {
        state.rememberSelection(.terminal(id), in: .bottom, session: session.id)
        state.rememberFocus(.terminal(id), in: session.id)
    }

    /// A terminal was just opened and its tab is in `session`'s layout: show it and give it focus.
    func didOpenTerminal(_ id: TerminalID, in session: Session) {
        state.select(.terminal(id), in: session)
        state.setFocus(.terminal(id), in: session)
    }

    /// A tab the daemon is about to add (its session event hasn't arrived): selected in `region` and focused, both
    /// validated on read.
    func willOpen(_ surface: Surface, in region: LayoutRegion, session: SessionID) {
        state.rememberSelection(surface, in: region, session: session)
        state.rememberFocus(surface, in: session)
    }
}
