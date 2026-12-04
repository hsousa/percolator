import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The questions an Archive asks (#836, #656, #1269), each holding the request so far (#1268 `ArchiveFlow`): the
/// answer extends it (`WorkspaceActions.answer`), so answers accumulate across refusals.
extension SceneModel {
    /// `workRunning` (`confirmingArchive`).
    struct ArchiveAsk: Identifiable, Equatable {
        let session: Session
        let flow: ArchiveFlow
        var id: SessionID { session.id }

        init(session: Session, flow: ArchiveFlow? = nil) {
            self.session = session
            self.flow = flow ?? ArchiveFlow(sessionID: session.id)
        }
    }

    /// `hasChildren` or `childrenWouldLoseWork` (`childArchive`), worded by `prompt`.
    struct ChildArchive: Identifiable, Equatable {
        let session: Session
        let flow: ArchiveFlow
        let prompt: ChildArchivePrompt
        var id: SessionID { session.id }
    }

    /// The parent's uncommitted changes or unmerged branch (`dirtyArchive`); `force` is added to `flow`.
    struct PendingArchive: Identifiable {
        let session: Session
        let refusal: ArchiveRefusal
        let flow: ArchiveFlow
        var id: SessionID { session.id }

        init(session: Session, refusal: ArchiveRefusal, flow: ArchiveFlow? = nil) {
            self.session = session
            self.refusal = refusal
            self.flow = flow ?? ArchiveFlow(sessionID: session.id)
        }
    }
}
