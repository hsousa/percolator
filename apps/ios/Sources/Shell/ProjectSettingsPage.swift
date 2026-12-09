import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project's settings page (#1099), pushed in the Settings sheet on its host's page: scoped to that host. Feature
/// sections follow the Project section.
struct ProjectSettingsPage: View {
    let host: HostConnection
    let project: ProjectID
    /// The simulator services section's reads and writes (#1324), loaded by the Form's `.task`, never a row's.
    @State private var simulatorServices: ProjectSimulatorServicesModel

    init(host: HostConnection, project: ProjectID) {
        self.host = host
        self.project = project
        _simulatorServices = State(initialValue: ProjectSimulatorServicesModel(store: host.store, project: project))
    }

    var body: some View {
        if let found = host.store.projects.first(where: { $0.id == project }) {
            let page = ProjectSettingsPageModel(project: found, hostName: host.name)
            let showsServices = ProjectSimulatorServicesSection.shows(host, project: found)
            Form {
                Section("Project") {
                    LabeledContent("Host") { Text(verbatim: page.hostName) }
                    LabeledContent("Location") {
                        Text(verbatim: page.location).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    .accessibilityIdentifier("project-settings-location")
                    LabeledContent("Repository") { Text(verbatim: page.repository) }
                }
                // Feature sections (#808 disk, #1068 Xcode) go here, each its own `Section`: no route of their own.
                if showsServices {
                    ProjectSimulatorServicesSection(host: host, model: simulatorServices)
                }
            }
            // Again when the host's defaults change (the inherited values move with them) or the section appears.
            .task(id: ServicesLoad(shows: showsServices, host: ProjectSimulatorServicesSection.loadKey(host))) { [simulatorServices] in
                if showsServices { await simulatorServices.load() }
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

/// What reloads the simulator services: the section appearing, and the host's defaults.
private struct ServicesLoad: Equatable {
    let shows: Bool
    let host: [SimulatorServicesState.Service]?
}
