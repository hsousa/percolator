import PercolatorClient
import SwiftUI

struct DetailView: View {
    @Environment(AppModel.self) private var app
    let scene: SceneModel

    var body: some View {
        let session = scene.selectedSession(in: app.store)
        let detail = SceneModel.detail(
            selected: scene.selectedSessionID, found: session != nil, connection: app.store.connection
        )
        if let session, detail == .session {
            Text(session.name)
                .font(.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(session.name)
                .accessibilityIdentifier("detail-title")
        } else if detail == .notFound {
            ContentUnavailableView(
                "Session Not Found", systemImage: "questionmark.folder",
                description: Text("It may have been archived.")
            )
        } else if detail == .connecting {
            ProgressView("Connecting…").accessibilityIdentifier("connecting-placeholder")
        } else {
            ContentUnavailableView(
                "No Session Selected", systemImage: "sidebar.left",
                description: Text("Choose a session in the sidebar.")
            )
        }
    }
}
