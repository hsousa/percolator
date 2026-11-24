import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Opening the sessions New Session and Fork Session make.
extension SceneModel {
    /// New Session on `host` listed `session`, before the create's answer: open it now (#946).
    func didList(_ session: Session, on host: HostRef) {
        guard selectedHost == host else { return }
        openedWhenListed.insert(session.id)
        selectedSessionID = session.id
    }

    /// New Session made `created`: select it, unless `didList` already did (the person may have moved on since); if its
    /// first prompt couldn't start, seed the prompt into the core agent's draft and say why above the composer. The session
    /// is kept either way.
    func didCreate(_ created: CreatedSession, prompt: String?) {
        if openedWhenListed.remove(created.session.id) == nil { selectedSessionID = created.session.id }
        guard let error = created.promptError, let agent = created.session.coreAgentID else { return }
        if let prompt { seedDraft(prompt, for: agent) }
        startErrors[agent] = ErrorMessage.text(for: error)
    }

    /// New Session on `host` made `created`: opened like a created session only while the window still shows that host, so
    /// a late answer never selects another host's session in this window (#267).
    func didCreate(_ created: CreatedSession, prompt: String?, on host: HostRef) {
        guard selectedHost == host else { return }
        didCreate(created, prompt: prompt)
    }
}
