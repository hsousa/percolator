import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct DetailView: View {
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let session = scene.sessionOnScreen(in: host.store)
        let project = scene.selectedProjectID.flatMap { id in host.store.projects.first { $0.id == id } }
        let detail = SceneModel.detail(
            selected: session?.id ?? scene.selectedSessionID, found: session != nil, connection: host.store.connection,
            hostState: HostStateModel(host.connection), keepsBrowserPage: scene.holdsShownBrowserPage(in: session),
            project: scene.selectedProjectID, projectFound: project != nil
        )
        // A project's workspace is the same view as a session's (#1635); without one (an older daemon) its page shows.
        if let session, detail == .session || detail == .project {
            // Follows the whole session (this body re-runs on every upsert of it); the workspace gets only what it
            // shows, so an upsert that changes none of that skips it (#634).
            SessionWorkspaceView(facts: WorkspaceFacts(session: session, projects: host.store.projects, providers: host.store.providers), scene: scene, host: host)
        } else {
            // Every other detail is one card on the window chrome too (#1501), like the workspace's regions.
            other(detail: detail, project: project)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .regionCard()
                .regionGutters()
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }

    @ViewBuilder
    private func other(detail: SceneModel.Detail, project: Project?) -> some View {
        if detail == .hostUnavailable {
            HostStateView(connection: host.connection)
        } else if let project, detail == .project {
            ProjectPage(project: project, scene: scene, host: host)
        } else if detail == .notFound {
            ContentUnavailableView(
                "Session Not Found", systemImage: "questionmark.folder",
                description: Text("It may have been archived.")
            )
            .emptyStateFill()
        } else if detail == .connecting {
            ProgressView("Connecting…").accessibilityIdentifier("connecting-placeholder")
        } else {
            ContentUnavailableView(
                "No Session Selected", systemImage: "sidebar.left",
                description: Text("Choose a session in the sidebar.")
            )
            .emptyStateFill()
        }
    }
}
