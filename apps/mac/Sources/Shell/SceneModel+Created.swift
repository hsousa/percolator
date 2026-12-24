import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Opening the sessions New Session and Fork Session make, and the agents New Agent adds (#1454).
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
    /// a late answer never selects another host's session in this window (#267).
    func didCreate(_ created: CreatedSession, prompt: String?, on host: HostRef) {
        guard selectedHost == host else { return }
        didCreate(created, prompt: prompt)
    }
}
