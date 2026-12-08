import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Build queue for the picked host: whether the daemon's `xcodebuild`/`swift` queue shims are on, whether the
/// user-level shims are installed, the UI-test VM (`VMImageSection`), the per-session simulator settings (`build-queue-sim-*`),
/// the host's simulator service defaults (`SimulatorServiceToggles`, #1323), the `xcode`, `tests` and `vm` budgets, "cores per build" and the
/// recent runs (`build-queue-run-<job>`, each opening its job window; `build-queue-recent-empty|failure|refresh`). Writes
/// go through `host.setSetting` (`setHostSetting`); the new value arrives by the `host.settings` event / slots snapshot,
/// so the controls always show what the host holds.
struct BuildQueuePane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(AppModel.self) private var app
    @State private var editor: HostSettingEditor
    @State private var idleEdit = BuildQueuePaneModel.SimIdleEdit()
    /// `host.setUserShims` in flight.
    @State private var userShimsBusy = false
    /// `slots.timelines` (#707): loaded on appear, again when the queue goes live, whenever its jobs change (one may
    /// have finished) and on Refresh.
    @State private var recent: SlotRecentRuns

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
        _recent = State(initialValue: SlotRecentRuns(store: store))
    }

    var body: some View {
        let model = BuildQueuePaneModel(settings: host.store.hostSettings, pools: host.slots.shown.pools)
        HostSettingsPaneShell(
            paneID: "build-queue-pane", loadingID: "build-queue-loading", isLoading: model.isLoading, editor: editor
        ) {
            form(model, editable: !readOnly)
        }
        // Again once the host's queue is live (a load before or during a disconnect failed).
        .task(id: host.slots.isLive) { await recent.load() }
        .onChange(of: model.simIdleMinutes) { _, minutes in idleEdit.hostChanged(minutes, writing: editor.isWriting) }
        // A refused edit: the controls go back to the host's value.
        .onChange(of: editor.refreshToken) { idleEdit.reset() }
        .onChange(of: host.slots.shown.jobs.map(\.id)) { Task { await recent.load() } }
    }

    /// Retained runs, newest first; each opens its job window.
    private var recentRuns: some View {
        Section {
            if let failure = recent.failure {
                Text(verbatim: failure).foregroundStyle(.secondary)
                    .accessibilityIdentifier("build-queue-recent-failure")
            }
            if recent.runs.isEmpty, recent.failure == nil {
                Text(recent.isLoading ? "Loading…" : "No runs yet").foregroundStyle(.secondary)
                    .accessibilityIdentifier("build-queue-recent-empty")
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ForEach(recent.runs) { run in
                    SlotRecentRunRow(SlotRecentRunPresentation(run: run, now: context.date)) {
                        app.openSlotJob(SlotJobWindowID(host: host.ref, jobID: run.jobID))
                    }
                    .id(run.jobID)
                }
            }
        } header: {
            HStack {
                Text("Recent runs")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await recent.load() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(recent.isLoading)
                    .help("Reload the retained runs")
                    .accessibilityIdentifier("build-queue-recent-refresh")
            }
        }
    }

    private func form(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        Form {
            Section("Queue") {
                Toggle(isOn: Binding(
                    get: { model.shimsOn },
                    set: { set(BuildQueuePaneModel.shimsKey, .bool($0), readOnly: !editable) }
                )) {
                    Text("Queue builds and tests from agents and terminals")
                }
                .disabled(!editable)
                .accessibilityIdentifier("build-queue-shims")
                .settingDetail("Their xcodebuild and swift commands wait their turn in this host's build queue instead of all running at once.")
                userShimsRow(model, editable: editable)
            }
            VMImageSection(host: host, editor: editor)
            if model.simIsolation != nil || model.simIdleMinutes != nil || model.simBootCap != nil {
                simulators(model, editable: editable)
            }
            if let groups = SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices) {
                Section {
                    SimulatorServiceToggles(
                        groups: groups, editable: editable, resetTitle: SimulatorServicesPresentation.resetToBuiltIn,
                        set: { id, running in
                            let write = SimulatorServicesPresentation.hostWrite(id, running: running)
                            set(write.key, write.value, readOnly: !editable)
                        },
                        reset: { id in
                            let write = SimulatorServicesPresentation.hostReset(id)
                            set(write.key, write.value, readOnly: !editable)
                        })
                } header: {
                    Text(verbatim: SimulatorServicesPresentation.hostTitle)
                } footer: {
                    Text(verbatim: SimulatorServicesPresentation.hostFooter)
                }
            }
            if !model.rows.isEmpty {
                Section {
                    ForEach(model.rows) { row in
                        Picker(selection: Binding(
                            get: { row.budget },
                            set: { set(BuildQueuePaneModel.budgetKey(row.name), .int($0), readOnly: !editable) }
                        )) {
                            ForEach(row.options, id: \.self) { Text($0, format: .number).tag($0) }
                        } label: {
                            Text(verbatim: row.title)
                        }
                        .disabled(!editable)
                        .accessibilityIdentifier(row.accessibilityID)
                        .settingDetail { Text(verbatim: row.detail) }
                    }
                    if let cores = model.cores { coresPicker(cores, editable: editable) }
                } header: {
                    Text("Limits")
                } footer: {
                    Text(verbatim: BuildQueuePaneModel.budgetsFooter)
                }
            }
            recentRuns
        }
        .formStyle(.grouped)
    }

    private func coresPicker(_ cores: BuildQueuePaneModel.Cores, editable: Bool) -> some View {
        Picker(selection: Binding(
            get: { cores.selection },
            set: { value in
                guard let write = BuildQueuePaneModel.coresValue(value) else { return }
                set(BuildQueuePaneModel.coresKey, write, readOnly: !editable)
            }
        )) {
            ForEach(cores.options) { Text(verbatim: $0.label).tag($0.value) }
        } label: {
            Text(verbatim: BuildQueuePaneModel.coresTitle)
        }
        .disabled(!editable)
        .accessibilityIdentifier("build-queue-cores")
        .settingDetail { Text(verbatim: BuildQueuePaneModel.coresDetail) }
    }

    /// Title + status subtitle (+ the PATH folder while installed), the Install/Remove button trailing.
    private func userShimsRow(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        LabeledContent {
            if userShimsBusy {
                ProgressView().controlSize(.small)
            } else if let title = model.userShimsActionTitle, let wanted = model.userShimsWanted {
                Button(title) { setUserShims(wanted) }
                    .disabled(!editable)
                    .accessibilityIdentifier("build-queue-user-shims-action")
            }
        } label: {
            Text("Queue builds started outside Percolator")
        }
        .settingDetail {
            Text(verbatim: model.userShimsText)
                .accessibilityIdentifier("build-queue-user-shims")
            if let directory = model.userShimsPATHDirectory {
                Text(verbatim: directory)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("build-queue-user-shims-instruction")
            }
        }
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
        } header: {
            Text("Simulators")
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

    /// Installs or removes the user shims on the host; a refusal (a file there that isn't xcslot's, no `xcslot`) shows in the
    /// pane's alert, success arrives by the `host.settings` event.
    private func setUserShims(_ installed: Bool) {
        let store = host.store, editor = editor
        userShimsBusy = true
        Task {
            defer { userShimsBusy = false }
            do { try await store.setUserShims(installed: installed) } catch {
                editor.refuse(ErrorMessage.text(for: error), resetControls: false)
            }
        }
    }

    private func set(_ key: String, _ value: HostSettingValue, readOnly: Bool) {
        let editor = editor
        Task { await editor.set(key, value, readOnly: readOnly) }
    }
}
