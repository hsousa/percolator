import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One window's state: its selection, tab selections and filter (restored on relaunch), plus transient UI state.
@MainActor @Observable
final class SceneModel {
    var state = ClientSceneState()
    var errorMessage: String?
    var newSessionProject: ProjectID?

    var selectedSessionID: SessionID? {
        get { state.selectedSession }
        set { state.selectedSession = newValue }
    }

    /// The string `@SceneStorage` keeps.
    var encoded: String { state.encoded() }

    func restore(from stored: String) {
        if let restored = ClientSceneState(encoded: stored) { state = restored }
    }

    func reconcile(with sessions: [Session]) {
        state = state.reconciled(with: sessions)
    }

    func selectedSession(in store: DaemonStore) -> Session? {
        selectedSessionID.flatMap { store.session($0) }
    }
}
