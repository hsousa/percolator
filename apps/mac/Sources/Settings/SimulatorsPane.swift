import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A page a Settings pane pushes onto the window's detail stack.
enum SettingsPage: Hashable {
    case simulatorServices
    /// A host or bundled panel's page (#1429), by name.
    case panel(String)
}

/// Settings > Simulators for the picked host: the per-session simulator settings (`build-queue-sim-*`, writes and limits in
/// `BuildQueuePaneModel`) and `simulator-services-link`, pushing the host's service defaults (`SimulatorServicesPage`).
/// None of it depends on the build queue being on.
struct SimulatorsPane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(SettingsHistory.self) private var history
    @State private var editor: HostSettingEditor
    @State private var idleEdit = BuildQueuePaneModel.SimIdleEdit()

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        let model = BuildQueuePaneModel(settings: host.store.hostSettings, pools: host.slots.shown.pools)
        // The window's detail stack (`SettingsView`) owns the pushed pages, so a refused edit rebuilding this pane keeps them.
        HostSettingsPaneShell(
            paneID: "simulators-pane", loadingID: "simulators-loading", isLoading: model.isLoading, editor: editor
        ) {
            form(model, editable: !readOnly)
        }
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .simulatorServices:
                SimulatorServicesPage(host: host).environment(\.hostPaneReadOnly, readOnly)
                    .toolbar { SettingsNavigationToolbar(history: history) }
            case .panel:
                // Pushed by `PanelsPane` only.
                EmptyView()
            }
        }
        .onChange(of: model.simIdleMinutes) { _, minutes in idleEdit.hostChanged(minutes, writing: editor.isWriting) }
        // A refused edit: the controls go back to the host's value.
        .onChange(of: editor.refreshToken) { idleEdit.reset() }
    }

    private func form(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        Form {
            if model.simIsolation != nil || model.simIdleMinutes != nil || model.simBootCap != nil {
                simulators(model, editable: editable)
            }
            if let mutes = SimulatorMuteSetting(host: host.store.hostSettings).isOn {
                Section {
                    Toggle(isOn: Binding(
                        get: { mutes }, set: { set(HostSettingKey.simulatorsMuteDuringTests, .bool($0), readOnly: !editable) }
                    )) {
                        Text(verbatim: SimulatorMuteSetting.title)
                    }
                    .disabled(!editable)
                    .accessibilityIdentifier("simulators-mute-tests")
                    .settingDetail { Text(verbatim: SimulatorMuteSetting.hostDetail) }
                }
            }
            if SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices) != nil {
                Section {
                    NavigationLink(value: SettingsPage.simulatorServices) {
                        Text(verbatim: SimulatorServicesPresentation.hostTitle)
                    }
                    .accessibilityIdentifier("simulator-services-link")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func simulators(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        Section {
            if let isolation = model.simIsolation {
                Toggle(isOn: Binding(
                    get: { isolation },
                    set: { set(BuildQueuePaneModel.simIsolationKey, .bool($0), readOnly: !editable) }
                )) {
                    Text("Give each session its own simulators")
                }
                .disabled(!editable)
                .accessibilityIdentifier("build-queue-sim-isolation")
                .settingDetail("Test runs that name a simulator use a private copy for that checkout, so sessions never boot, install on or wipe each other's.")
            }
            if let cap = model.simBootCap { simBootCapPicker(cap, editable: editable) }
            if let minutes = model.simIdleMinutes {
                let idle = Binding(get: { idleEdit.shown(host: minutes) },
                                   set: { setIdle($0, host: minutes, readOnly: !editable) })
                LabeledContent {
                    HStack(spacing: Spacing.s) {
                        TextField("Minutes", value: idle, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .accessibilityIdentifier("build-queue-sim-idle")
                        Text("minutes")
                        Stepper("Minutes", value: idle, in: BuildQueuePaneModel.simIdleRange)
                            .labelsHidden()
                            .accessibilityIdentifier("build-queue-sim-idle-stepper")
                    }
                } label: {
                    Text("Shut down idle session simulators after")
                }
                .disabled(!editable || !model.simIdleEditable)
                .settingDetail("Frees the memory a session's booted simulator holds once nothing uses it. 0 minutes never shuts them down.")
            }
        } footer: {
            if model.simBootCap != nil { Text(verbatim: BuildQueuePaneModel.simulatorsFooter) }
        }
    }

    private func simBootCapPicker(_ cap: BuildQueuePaneModel.SimBootCap, editable: Bool) -> some View {
        LabeledContent {
            HStack(spacing: Spacing.s) {
                Picker(selection: Binding(
                    get: { cap.selection },
                    set: { value in
                        guard let write = BuildQueuePaneModel.simBootCapValue(value) else { return }
                        set(BuildQueuePaneModel.simBootCapKey, write, readOnly: !editable)
                    }
                )) {
                    ForEach(cap.options) { Text(verbatim: $0.label).tag($0.value) }
                } label: {
                    Text(verbatim: BuildQueuePaneModel.simBootCapTitle)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("build-queue-sim-boot-cap")
                Text("booted")
            }
        } label: {
            Text(verbatim: BuildQueuePaneModel.simBootCapTitle)
        }
        .disabled(!editable)
        .settingDetail { Text(verbatim: BuildQueuePaneModel.simBootCapDetail) }
    }

    private func setIdle(_ minutes: Int, host: Int, readOnly: Bool) {
        guard let value = BuildQueuePaneModel.simIdleValue(minutes) else {
            return editor.refuse(BuildQueuePaneModel.simIdleRefusal)
        }
        guard idleEdit.edit(minutes, host: host) != nil else { return }
        set(BuildQueuePaneModel.simIdleKey, value, readOnly: readOnly)
    }

    private func set(_ key: String, _ value: HostSettingValue, readOnly: Bool) {
        let editor = editor
        Task { await editor.set(key, value, readOnly: readOnly) }
    }
}
