import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Build queue for the picked host: whether the daemon's `xcodebuild`/`swift` queue shims are on, whether the
/// user-level shims are installed, the UI-test VM (`VMImageSection`), the per-session simulator settings (`build-queue-sim-*`), each pool's budget and the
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
        let model = BuildQueuePaneModel(settings: host.store.hostSettings, pools: host.slots.snapshot.pools)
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
        .onChange(of: host.slots.snapshot.jobs.map(\.id)) { Task { await recent.load() } }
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
                    recentRow(SlotRecentRunPresentation(run: run, now: context.date))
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

    private func recentRow(_ row: SlotRecentRunPresentation) -> some View {
        Button {
            app.openSlotJob(SlotJobWindowID(host: host.ref, jobID: row.id))
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: row.symbol).foregroundStyle(row.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Spacing.s)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: row.state).font(.caption)
                    if let when = row.when { Text(verbatim: when).font(.caption).foregroundStyle(.secondary) }
                }
                .monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show this run's output and progress")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(row.accessibilityID)
    }

    private func form(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        Form {
            Section("Queue") {
                Toggle(isOn: Binding(
                    get: { model.shimsOn },
                    set: { set(BuildQueuePaneModel.shimsKey, .bool($0), readOnly: !editable) }
                )) {
                    Text("Queue builds and tests")
                    Text("Agents and terminals run xcodebuild and swift through this host's build queue.")
                }
                .disabled(!editable)
                .accessibilityIdentifier("build-queue-shims")
                userShimsRow(model, editable: editable)
            }
            VMImageSection(host: host, editor: editor)
            if model.simIsolation != nil || model.simIdleMinutes != nil {
                simulators(model, editable: editable)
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
                            Text(verbatim: row.detail)
                        }
                        .disabled(!editable)
                        .accessibilityIdentifier(row.accessibilityID)
                    }
                } header: {
                    Text("Running at once")
                } footer: {
                    Text(verbatim: BuildQueuePaneModel.budgetsFooter)
                }
            }
            recentRuns
        }
        .formStyle(.grouped)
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
            Text("Builds started outside Percolator")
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
                Toggle("Give each session its own simulators", isOn: Binding(
                    get: { isolation },
                    set: { set(BuildQueuePaneModel.simIsolationKey, .bool($0), readOnly: !editable) }
                ))
                .disabled(!editable)
                .accessibilityIdentifier("build-queue-sim-isolation")
            }
            if let minutes = model.simIdleMinutes {
                let idle = Binding(get: { idleEdit.shown(host: minutes) },
                                   set: { setIdle($0, host: minutes, readOnly: !editable) })
                LabeledContent("Shut down idle session simulators after") {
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
                }
                .disabled(!editable || !model.simIdleEditable)
            }
        } header: {
            Text("Simulators")
        } footer: {
            VStack(alignment: .leading) {
                if model.simIsolation != nil {
                    Text("Test runs that name a simulator use a private copy for this checkout.")
                }
                if model.simIdleMinutes != nil {
                    Text("0 minutes never shuts them down.")
                }
            }
        }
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
