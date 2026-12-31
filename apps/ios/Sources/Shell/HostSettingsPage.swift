import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A paired host's settings page (#1099), pushed in the Settings sheet: who it is and how it's reached, its projects
/// (each opening its settings page) and feature sections while connected, then Unpair.
struct HostSettingsPage: View {
    let host: HostConnection
    let hosts: HostsStore

    @State private var confirmingUnpair = false
    @State private var unpairError: String?

    var body: some View {
        let page = HostSettingsPageModel(host)
        Form {
            Section("Connection") {
                LabeledContent("Status") {
                    Label {
                        Text(page.status)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(page.dot.color).imageScale(.small)
                    }
                    .labelStyle(.titleAndIcon)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(page.status)
                .accessibilityIdentifier("host-settings-status")
                if let route = page.route {
                    LabeledContent("Route") { Text(verbatim: route) }
                        .accessibilityIdentifier("host-settings-route")
                }
                if let version = page.version {
                    LabeledContent("Percolator") { Text(verbatim: version) }
                        .accessibilityIdentifier("host-settings-version")
                }
            }
            if page.showsHostSections {
                if !page.projects.isEmpty {
                    Section("Projects") {
                        ForEach(page.projects) { project in
                            NavigationLink(value: IOSSettingsRoute.project(host.ref, project.id)) {
                                Label { Text(verbatim: project.name) } icon: { Image(systemName: "folder") }
                            }
                            .accessibilityIdentifier("host-settings-project-\(project.name)")
                        }
                    }
                }
                // Feature sections (#808 disk, #1068 Xcode, VM images) go here, each its own `Section`: shown only while
                // connected, no route of their own.
                KeepAwakeSection(host: host)
                BrowserSleepSection(host: host)
                BrowserIssueSectionSection(host: host)
                HostIssuePromptSection(host: host)
                HostSimulatorMuteSection(host: host)
                if SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices) != nil {
                    Section {
                        NavigationLink(value: IOSSettingsRoute.hostSimulatorServices(host.ref)) {
                            Text(verbatim: SimulatorServicesPresentation.hostTitle)
                        }
                        .accessibilityIdentifier("host-settings-sim-services")
                    }
                }
                if host.store.supports(method: "panel.catalog") {
                    Section {
                        NavigationLink(value: IOSSettingsRoute.hostPanels(host.ref)) { Text("Panels") }
                            .accessibilityIdentifier("host-settings-panels")
                    }
                }
            }
            if page.canUnpair {
                Section {
                    Button("Unpair \(page.name)…", role: .destructive) { confirmingUnpair = true }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("host-settings-unpair")
                } footer: {
                    if let unpairError {
                        Text(unpairError).foregroundStyle(.statusError)
                    } else {
                        Text("This \(UIDevice.current.model) stops connecting to \(page.name). Pairing again needs a new invitation.")
                    }
                }
            }
        }
        .navigationTitle(page.name)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("host-settings")
        .alert("Unpair \(page.name)?", isPresented: $confirmingUnpair) {
            Button("Unpair", role: .destructive) { unpair() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its sessions and notifications leave this \(UIDevice.current.model).")
        }
    }

    /// Forgets the host; the Settings stack drops its pages (`IOSSettingsRoute.kept`) once it's gone.
    private func unpair() {
        guard let id = host.remote?.id else { return }
        unpairError = nil
        Task {
            do { try await hosts.removeHost(id) } catch { unpairError = ErrorMessage.text(for: error) }
        }
    }
}
