import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Page notes of this window's browser tabs (#1646).
extension SceneModel {
    func notesModel(for key: BrowserTabKey, store: DaemonStore) -> BrowserNotesModel { pageNotes.model(for: key, store: store) }

    /// The agent whose tab this window last showed or focused in `session`; nil: none.
    func lastViewedAgent(in session: Session) -> AgentID? {
        pageNotes.lastViewedAgent(in: session, selection: selection(in: session))
    }
}
