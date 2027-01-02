import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project's settings page (#1099), pushed in the Settings sheet on its host's page: scoped to that host. Feature
/// sections follow the Project section.
struct ProjectSettingsPage: View {
    let host: HostConnection
    let project: ProjectID
    let icons: ProjectIconCache?

    var body: some View {
        if let found = host.store.projects.first(where: { $0.id == project }) {
            let page = ProjectSettingsPageModel(project: found, hostName: host.name)
            Form {
                Section("Project") {
                    NavigationLink(value: IOSSettingsRoute.projectEditor(host.ref, project)) {
                        HStack(spacing: Spacing.m) {
                            ProjectEditorTile(project: found, icons: icons, side: 30)
                            VStack(alignment: .leading, spacing: Spacing.xxs) {
                                Text(verbatim: found.name)
                                let sources = ProjectIdentitySource.summary(of: found)
                                Group {
                                    if sources.isEmpty { Text("Name, color and icon") } else { Text(verbatim: sources.joined(separator: "\n")) }
                                }
                                .font(.footnote).foregroundStyle(.secondary)
                                .accessibilityIdentifier("project-settings-source")
                            }
                        }
                    }
                    .accessibilityIdentifier("project-settings-edit")
                    LabeledContent("Host") { Text(verbatim: page.hostName) }
                    LabeledContent("Location") {
                        Text(verbatim: page.location).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    .accessibilityIdentifier("project-settings-location")
                    LabeledContent("Repository") { Text(verbatim: page.repository) }
                }
                // Feature sections (#808 disk, #1068 Xcode) go here, each its own `Section`: no route of their own.
                if WorktreeSetupSections.shows(host, project: found) { WorktreeSetupSections(host: host, project: found) }
                if ProjectIssuePromptSection.shows(host, project: found) { ProjectIssuePromptSection(host: host, project: found) }
                if ProjectSimulatorMuteSection.shows(host, project: found) { ProjectSimulatorMuteSection(host: host, project: found) }
                if ProjectSimulatorServicesPage.shows(host, project: found) {
                    Section {
                        NavigationLink(value: IOSSettingsRoute.projectSimulatorServices(host.ref, project)) {
                            Text(verbatim: SimulatorServicesPresentation.hostTitle)
                        }
                        .accessibilityIdentifier("project-settings-sim-services")
                    }
                }
                if host.store.supports(method: "panel.catalog") {
                    Section {
                        NavigationLink(value: IOSSettingsRoute.projectPanels(host.ref, project)) { Text("Panels") }
                            .accessibilityIdentifier("project-settings-panels")
                    }
                }
            }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("project-settings")
        } else {
            // Removed, or the host isn't connected (its projects aren't known).
            ContentUnavailableView("Project Unavailable", systemImage: "folder.badge.questionmark",
                                   description: Text("\(host.name) isn’t connected, or the project was removed."))
                .emptyStateFill()
                .accessibilityIdentifier("project-settings-unavailable")
        }
    }
}
