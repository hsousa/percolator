import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Project settings > Panels (#1429): the one row (`settings-panels-link`) pushing the project's own panels, from its
/// root checkout's `.percolator/panels`, with their approval and overrides, then the host's with this project's values
/// (#1516). Hidden before protocol 213.
struct ProjectPanelsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        if host.store.supports(method: "panel.catalog") {
            Section {
                NavigationLink {
                    ProjectPanelsPage(project: project, scene: scene, host: host)
                } label: {
                    Text("Panels")
                }
                .accessibilityIdentifier("settings-panels-link")
            }
        }
    }
}

/// The project's panels (`settings-panels-page`); each row pushes its `PanelSettingsDetail`, where an unapproved one shows
/// its approval. A refusal shows in the window's alert.
private struct ProjectPanelsPage: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @State private var model: PanelSettingsModel
    @State private var shown = 0

    init(project: Project, scene: SceneModel, host: HostScope) {
        self.project = project
        self.scene = scene
        self.host = host
        _model = State(initialValue: PanelSettingsModel(store: host.store, scope: .project(project.id)))
    }

    var body: some View {
        let store = host.store
        let reveal: ((String) -> Void)? = host.ref == .local ? { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) } : nil
        Form {
            PanelSettingsSections(model: model, settings: store.panelSettings(for: model.scope), editable: true, run: run) { row in
                NavigationLink {
                    PanelSettingsDetail(store: store, scope: row.scope, name: row.name, editable: true, run: run, reveal: reveal)
                        .onDisappear { shown += 1 }
                } label: {
                    PanelSettingsRowLabel(row: row)
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-panels-page")
        .navigationTitle("Panels")
        // Again on return from a panel's page: an approval or a newer run shows.
        .task(id: shown) { await model.load() }
    }

    private func run(_: String, _ work: @escaping @MainActor () async throws -> Void) {
        perform(scene, work)
    }
}
