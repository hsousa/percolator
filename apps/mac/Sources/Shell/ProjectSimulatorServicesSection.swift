import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Project settings > Simulators, git projects only: whether test runs mute them (#1612; hidden before protocol 243) and
/// the row (`settings-sim-services-link`) pushing the project's service overrides (#1323, ADR 0045; before 186).
struct ProjectSimulatorServicesSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let mute = SimulatorMuteSetting(project: project)
        if let mutes = mute.isOn {
            Section {
                ScopedSettingRow(title: "Mute During Test Runs", key: .muteSimulatorsDuringTests, project: project, scene: scene, host: host) {
                    Toggle("Mute During Test Runs", isOn: Binding(
                        get: { mutes }, set: { sendSetting(mute.write($0), project: project.id, scene: scene, store: host.store) }))
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("settings-sim-mute")
                }
            } header: {
                Text("Simulators")
            } footer: {
                Text(verbatim: SimulatorMuteSetting.projectDetail)
            }
        }
        if host.store.supports(method: "project.simulatorServices") {
            Section {
                NavigationLink {
                    ProjectSimulatorServicesPage(project: project, scene: scene, host: host)
                } label: {
                    Text(verbatim: SimulatorServicesPresentation.hostTitle)
                }
                .accessibilityIdentifier("settings-sim-services-link")
            }
        }
    }
}

/// The project root checkout's services (`settings-sim-services-page`), each with the value the host gives it and the
/// project's own (shared `.percolator.json`), entitlement suggestions and runtime drift. `ProjectSimulatorServicesModel`
/// reads on appear and again when the host's defaults change; an edit shows its answer and when it applies
/// (`settings-sim-services-applies`).
private struct ProjectSimulatorServicesPage: View {
    let scene: SceneModel
    let host: HostScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: ProjectSimulatorServicesModel

    init(project: Project, scene: SceneModel, host: HostScope) {
        self.scene = scene
        self.host = host
        _model = State(initialValue: ProjectSimulatorServicesModel(store: host.store, project: project.id))
    }

    var body: some View {
        let store = host.store
        let groups = model.state.map {
            SimulatorServicesPresentation.projectGroups($0, host: store.hostSettings?.simulatorServices)
        }
        Form {
            Section {
                Text(verbatim: SimulatorServicesPresentation.projectFooter).foregroundStyle(.secondary)
                if groups == nil {
                    if let failure = model.failure {
                        Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings-sim-services-failure")
                    } else {
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                }
                if let applies = model.applies {
                    Label(applies, systemImage: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings-sim-services-applies")
                        .id(applies)
                }
            }
            SimulatorServiceSections(
                groups: groups ?? [], editable: true, resetTitle: SimulatorServicesPresentation.resetToHost,
                set: { id, running in
                    write(SimulatorServicesPresentation.projectChange(id, running: running, in: groups ?? []))
                },
                reset: { id in write(SimulatorServicesPresentation.projectChange(id, running: nil, in: groups ?? [])) })
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: groups?.map(\.showsParts))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-sim-services-page")
        .navigationTitle(SimulatorServicesPresentation.hostTitle)
        // Again when the host's defaults change: the inherited values move with them.
        .task(id: store.hostSettings?.simulatorServices) { await model.load() }
    }

    private func write(_ change: SimulatorServicesPresentation.ProjectChange) {
        perform(scene) { [model] in try await model.write(change) }
    }
}
