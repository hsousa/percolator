import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Home tab of a project's home session (until #893 retires it): the project's details (read-only; Edit in
/// Settings opens the project page's Settings, #892) and its archived sessions (`ArchivedHistorySection`).
/// Built from `store.archivedSessions` and the home session (#636): a live session's update never re-runs it.
struct HomeSurface: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let store = host.store
        if let project = store.projects.first(where: { $0.id == session.projectID }) {
            let model = HomeModel(
                project: project, sessions: store.archivedSessions + [project.homeSessionID.flatMap(store.session)].compactMap(\.self),
                accountName: { AccountDisplay.label(for: $0, in: store.accounts) },
                trust: host.trust.status(for: project.id)?.state
            )
            Form {
                details(model, project: project.id)
                ArchivedHistorySection(rows: model.history, scene: scene, host: host, idPrefix: "home")
            }
            .formStyle(.grouped)
            .task(id: project.id) { await host.trust.refresh(project.id) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home-surface")
        } else {
            ContentUnavailableView("No Project", systemImage: "questionmark.folder")
                .accessibilityIdentifier("home-surface")
        }
    }

    private func details(_ model: HomeModel, project: ProjectID) -> some View {
        Section {
            ForEach(model.details, id: \.key) { detail in
                LabeledContent(detail.label) {
                    // Keyed by its text: a grouped Form's accessibility copy would otherwise keep the first value.
                    Text(verbatim: detail.value)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail.value)
                        .accessibilityIdentifier("home-detail-\(detail.key.rawValue)")
                        .id(detail.value)
                }
            }
            HStack {
                Spacer()
                Button("Edit in Settings") { scene.showProjectPage(project, tab: .settings) }
                    .accessibilityIdentifier("home-edit-settings")
            }
        } header: {
            Text("Details").accessibilityIdentifier("home-details")
        }
    }
}
