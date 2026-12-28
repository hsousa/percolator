import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Notes of this window's browser (#1646) and simulator tabs (#1648).
extension SceneModel {
    func notesModel(for key: BrowserTabKey, store: DaemonStore) -> TabNotesModel { pageNotes.model(for: key, store: store) }
    func notesModel(for key: SimulatorTabKey, store: DaemonStore) -> TabNotesModel { pageNotes.model(for: key, store: store) }

    /// The agent whose tab this window last showed or focused in `session`; nil: none.
    func lastViewedAgent(in session: Session) -> AgentID? {
        pageNotes.lastViewedAgent(in: session, selection: selection(in: session))
    }
}
