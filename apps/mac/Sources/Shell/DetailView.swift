import PercolatorClient
import SwiftUI

struct DetailView: View {
    @Environment(AppModel.self) private var app
    let scene: SceneModel

    var body: some View {
        if let session = scene.selectedSession(in: app.store) {
            Text(session.name)
                .font(.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(session.name)
                .accessibilityIdentifier("detail-title")
        } else if scene.selectedSessionID != nil, app.store.connection != .connecting {
            ContentUnavailableView(
                "Session Not Found", systemImage: "questionmark.folder",
                description: Text("It may have been archived.")
            )
        } else if scene.selectedSessionID != nil {
            ProgressView("Connecting…").accessibilityIdentifier("connecting-placeholder")
        } else {
            ContentUnavailableView(
                "No Session Selected", systemImage: "sidebar.left",
                description: Text("Choose a session in the sidebar.")
            )
        }
    }
}
