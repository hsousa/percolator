import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Project settings > Simulator services (#1323, ADR 0045): the project root checkout's services, each with the value the
/// host gives it and the project's own (shared `.percolator.json`), entitlement suggestions and runtime drift.
/// `ProjectSimulatorServicesModel` reads on appear and again when the host's defaults change; an edit shows its answer and
/// when it applies (`settings-sim-services-applies`). Hidden before protocol 186; git projects only. `ProjectPage` keys
/// the page by project id, so the model is the shown project's.
struct ProjectSimulatorServicesSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @State private var model: ProjectSimulatorServicesModel

    init(project: Project, scene: SceneModel, host: HostScope) {
        self.project = project
        self.scene = scene
        self.host = host
        _model = State(initialValue: ProjectSimulatorServicesModel(store: host.store, project: project.id))
    }

    var body: some View {
        let store = host.store
        if store.supports(method: "project.simulatorServices") {
            Section {
                if let state = model.state {
                    SimulatorServiceToggles(
                        groups: SimulatorServicesPresentation.projectGroups(state, host: store.hostSettings?.simulatorServices),
                        editable: true, resetTitle: SimulatorServicesPresentation.resetToHost,
                        set: { id, running in write(id, running: running) },
                        reset: { id in write(id, running: nil) })
                } else if let failure = model.failure {
                    Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings-sim-services-failure")
                } else {
                    Text("Loading…").foregroundStyle(.secondary)
                }
                if let applies = model.applies {
                    Label(applies, systemImage: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings-sim-services-applies")
                        .id(applies)
                }
            } header: {
                Text(verbatim: SimulatorServicesPresentation.hostTitle)
            } footer: {
                Text(verbatim: SimulatorServicesPresentation.projectFooter)
            }
            // Again when the host's defaults change: the inherited values move with them.
            .task(id: store.hostSettings?.simulatorServices) { await model.load() }
        }
    }

    /// `running` nil = Use Host Default (the key leaves the shared file).
    private func write(_ id: String, running: Bool?) {
        perform(scene) { [model] in try await model.write(id, running: running) }
    }
}
