import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// One window's state: its selection, tab selections and filter (restored on relaunch), plus transient UI state.
@MainActor @Observable
final class SceneModel {
    /// This window's identity for `AppModel.setViewing`.
    let id = UUID()
    var state = ClientSceneState()
    var errorMessage: String?
    /// A hand-off was refused because the agent is working: asks whether to interrupt it.
    var handoffConfirmation: AgentID?
    /// "Return to Rendered" was pressed: asks before ending the Claude session running in the terminal.
    var returnConfirmation: AgentID?
    /// A tab close that asks first (`TabCloseConfirmation`): an agent tab, or a hand-off's terminal.
    var closeConfirmation: TabCloseConfirmation?
    var newSessionProject: ProjectID?
    /// The project whose tint popover is open.
    var tintProject: ProjectID?

    struct TrustReview: Identifiable {
        /// What the person is shown, and therefore what an approval names.
        let status: ProjectTrustStatus
        /// The repo's commands changed while the person was reviewing an earlier version.
        var changedWhileReviewing = false
        var id: ProjectID { status.projectID }
    }

    var trustReview: TrustReview?

    var selectedSessionID: SessionID? {
        get { state.selectedSession }
        set { state.selectedSession = newValue }
    }

    /// The string `@SceneStorage` keeps.
    var encoded: String { state.encoded() }

    /// Restores the stored state and, when the daemon's sessions are already known (`sessions` non-nil), reconciles
    /// it in the same step, so a stale selection is dropped whichever of restore and connect comes first.
    func restore(from stored: String, reconcilingWith sessions: [Session]? = nil) {
        if let restored = ClientSceneState(encoded: stored) { state = restored }
        if let sessions { reconcile(with: sessions) }
    }

    /// The selected session was archived: nothing is selected any more.
    func didArchive(_ id: SessionID) {
        if selectedSessionID == id { selectedSessionID = nil }
    }

    enum Detail: Equatable {
        case session, none, notFound, connecting
    }

    /// What the detail column shows. "Not found" only once connected: before that (or while reconnecting, or against
    /// a mismatched daemon) the store simply has no sessions yet.
    static func detail(selected: SessionID?, found: Bool, connection: DaemonStore.Connection) -> Detail {
        guard selected != nil else { return .none }
        if found { return .session }
        if case .connected = connection { return .notFound }
        return .connecting
    }

    func reconcile(with sessions: [Session]) {
        state = state.reconciled(with: sessions)
    }

    func selectedSession(in store: DaemonStore) -> Session? {
        selectedSessionID.flatMap { store.session($0) }
    }

    /// Selects the next (`+1`) or previous (`-1`) tab in the main region, wrapping around.
    func cycleMainTab(_ step: Int, in session: Session) {
        let tabs = session.effectiveLayout.main
        guard !tabs.isEmpty else { return }
        let current = state.selection(in: session).main.flatMap { tabs.firstIndex(of: $0) } ?? 0
        state.select(tabs[(current + step + tabs.count) % tabs.count], in: session)
    }
}
