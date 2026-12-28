import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The notes overlay over a tab's page while its notes mode is on. A leaf view: pins and highlight never re-run the tab body.
struct BrowserNotesLayer: View {
    let model: TabNotesModel
    let scene: SceneModel
    let host: HostScope
    /// Nil until the page's place is known (no video yet).
    let geometry: PageNotesGeometry?
    @Binding var focus: PageNotesFocus

    var body: some View {
        if model.isActive, let geometry, let session = host.store.session(model.sessionID) {
            PageNotesOverlay(
                model: model, session: session, providers: host.store.providers, lastViewed: scene.lastViewedAgent(in: session),
                geometry: geometry, messageFocusRequests: focus.message, focusPage: { focus.page += 1 })
        }
    }
}
