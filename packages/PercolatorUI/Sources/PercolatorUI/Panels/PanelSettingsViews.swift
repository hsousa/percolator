import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Runs one Settings > Panels write (an override, an approval); the app shows a refusal its own way.
public typealias PanelSettingsRun = @MainActor (_ work: @escaping @MainActor () async throws -> Void) -> Void

/// Settings > Panels' list (#1429), Mac and iOS: the scope's groups of one-line rows (`panel-settings-row-<name>`), the
/// overrides kept for panels that aren't there anymore (`panel-settings-remove-<name>`), or why there is nothing. The app
/// wraps each row in its own navigation link (`link`) to `PanelSettingsDetail`.
public struct PanelSettingsSections<Link: View>: View {
    let model: PanelSettingsModel
    let settings: PanelSettingsValues
    let editable: Bool
    let run: PanelSettingsRun
    let link: (PanelSettingsPresentation.Row) -> Link

    public init(
        model: PanelSettingsModel, settings: PanelSettingsValues, editable: Bool, run: @escaping PanelSettingsRun,
        @ViewBuilder link: @escaping (PanelSettingsPresentation.Row) -> Link
    ) {
        self.model = model
        self.settings = settings
        self.editable = editable
        self.run = run
        self.link = link
    }

    public var body: some View {
        if let panels = model.panels {
            let groups = PanelSettingsPresentation.groups(panels, hostPanels: model.hostPanels ?? [], scope: model.scope, settings: settings)
            // A project without panels says so above the host's.
            if panels.isEmpty {
                Section {
                    Text(verbatim: emptyText).foregroundStyle(.secondary).accessibilityIdentifier("panel-settings-empty")
                }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.rows) { row in
                        if row.info != nil {
                            link(row)
                        } else {
                            PanelSettingsRowLabel(row: row).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(verbatim: group.title)
                }
            }
            if let failure = model.hostFailure {
                Section {
                    Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("panel-settings-host-failure")
                } header: {
                    Text(loc("This Mac"))
                }
            }
            let missing = missing(panels)
            if !missing.isEmpty {
                Section {
                    ForEach(missing) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: item.panel)
                                Text(verbatim: item.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(loc("Remove")) { run { [model] in try await model.remove(item) } }
                                .disabled(!editable)
                                .accessibilityIdentifier("panel-settings-remove-\(item.id)")
                        }
                    }
                } header: {
                    Text(loc("Settings for missing panels"))
                } footer: {
                    Text(loc("These panels were removed or renamed. Their settings are kept until you remove them."))
                }
            }
        } else {
            Section {
                if let failure = model.failure {
                    Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("panel-settings-failure")
                } else {
                    Text(loc("Loading…")).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// A project's wait for the host's list: a name there may be one of the host's panels.
    private func missing(_ panels: [PanelInfo]) -> [PanelSettingsPresentation.MissingOverride] {
        if case .project = model.scope {
            guard let hostPanels = model.hostPanels else { return [] }
            return PanelSettingsPresentation.missingOverrides(panels + hostPanels, scope: model.scope, settings: settings)
        }
        return PanelSettingsPresentation.missingOverrides(panels, scope: model.scope, settings: settings)
    }

    private var emptyText: String {
        switch model.scope {
        case .host, .hostPanel: loc("No panels on this host.")
        case .project: loc("This project has no panels. A panel is a folder in .percolator/panels.")
        }
    }
}

/// A panels list row: symbol, title and the state caption in one line.
public struct PanelSettingsRowLabel: View {
    let row: PanelSettingsPresentation.Row

    public init(row: PanelSettingsPresentation.Row) { self.row = row }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: row.symbol ?? "rectangle.3.group")
                .frame(width: 20)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title)
                Text(verbatim: row.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("panel-settings-row-\(row.name)")
    }
}

/// One panel's Settings page (#1429, `panel-settings-detail`): the approval it waits for (project panels), what it is and
/// where it lives, on the host's page with Customize, Compare and Reset to Bundled (#1430), its props (`PanelPropsSections`),
/// the refresh while hidden and interval overrides (Default removes them), and its last run with Show Output.
/// A host panel in a project (#1516) shows its source, props and refresh only: the rest is the host's. Reads its own catalog
/// on appear.
public struct PanelSettingsDetail: View {
    let name: String
    let store: DaemonStore
    let editable: Bool
    let run: PanelSettingsRun
    let reveal: ((String) -> Void)?
    @State private var model: PanelSettingsModel
    @State private var showsOutput = false
    @State private var comparing: PanelCompareModel?
    @State private var confirmsReset = false

    /// `reveal`: shows the folder in Finder (This Mac's only); nil offers Copy Path.
    public init(
        store: DaemonStore, scope: PanelSettingsPresentation.Scope, name: String, editable: Bool, run: @escaping PanelSettingsRun,
        reveal: ((String) -> Void)?
    ) {
        self.name = name
        self.store = store
        self.editable = editable
        self.run = run
        self.reveal = reveal
        _model = State(initialValue: PanelSettingsModel(store: store, scope: scope, listsHostPanels: false))
    }

    public var body: some View {
        Form {
            if let info = model.panel(named: name) {
                content(info)
            } else if model.panels != nil {
                Section { Text(loc("This panel isn't there anymore.")).foregroundStyle(.secondary) }
            } else if let failure = model.failure {
                Section { Text(verbatim: ErrorMessage.text(for: failure)).foregroundStyle(.secondary) }
            } else {
                Section { Text(loc("Loading…")).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel-settings-detail")
        .navigationTitle(model.panel(named: name).map(PanelSettingsPresentation.title(of:)) ?? name)
        .task { await model.load() }
    }

    @ViewBuilder private func content(_ info: PanelInfo) -> some View {
        if let approval = info.approval {
            Section {
                Text(verbatim: approval.changed
                    ? loc("This panel changed since you approved it. It runs a program from the project: review it, then approve it again.")
                    : loc("This panel runs a program from the project. Review its folder, then approve it to let it run."))
                Button(loc("Approve")) { run { [model] in try await model.approve(info) } }
                    .disabled(!editable)
                    .accessibilityIdentifier("panel-settings-approve")
            }
        }
        about(info)
        if !inProject, let lines = PanelCapabilityText.lines(info.capabilities) {
            Section {
                ForEach(lines) { line in
                    Label { Text(verbatim: line.text).accessibilityIdentifier(line.id) } icon: { Image(systemName: "checkmark.circle") }
                }
            } header: {
                Text(verbatim: PanelCapabilityText.title)
            }
        }
        PanelPropsSections(info: info, model: model, settings: settings, editable: canSet, run: run)
        if info.error == nil { refresh(info) }
        if !inProject { lastRun(info) }
    }

    /// What the panel is, where it came from and where it lives (Reveal in Finder on This Mac, else Copy Path), with what
    /// the host's page offers for a bundled one (#1430).
    private func about(_ info: PanelInfo) -> some View {
        let customization = model.scope == .host ? info.customization : nil
        return Section {
            LabeledContent(loc("Source")) { Text(verbatim: sourceText(info)) }
            if !inProject {
                LabeledContent(loc("Folder")) {
                    Text(verbatim: info.folder)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("panel-settings-folder")
                }
            }
            if let error = info.error {
                Text(verbatim: error).foregroundStyle(.red).accessibilityIdentifier("panel-settings-error")
            }
            if model.scope == .host,
               let note = PanelSettingsPresentation.projectsNote(info.name, projects: store.projects) {
                Text(verbatim: note).foregroundStyle(.secondary).accessibilityIdentifier("panel-settings-projects-note")
            }
            if customization == .outdated {
                Label {
                    Text(verbatim: PanelSettingsPresentation.outdatedTitle).accessibilityIdentifier("panel-settings-outdated")
                } icon: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }
            if !inProject { folderButton(info) }
            bundledButtons(info, PanelSettingsPresentation.bundledActions(customization)).disabled(!editable)
        } footer: {
            if let customization {
                Text(verbatim: PanelSettingsPresentation.bundledNote(customization)).accessibilityIdentifier("panel-settings-bundled-note")
            }
        }
        .sheet(item: $comparing) { compare in
            PanelCompareSheet(model: compare) { kept in
                comparing = nil
                if kept { Task { await model.load() } }
            }
        }
    }

    @ViewBuilder private func folderButton(_ info: PanelInfo) -> some View {
        if let reveal {
            Button(loc("Reveal in Finder")) { reveal(info.folder) }.accessibilityIdentifier("panel-settings-reveal")
        } else {
            Button(loc("Copy Path")) { PlatformServices.copyText(info.folder) }.accessibilityIdentifier("panel-settings-copy-path")
        }
    }

    /// Customize, or Compare and Reset to Bundled (#1430).
    @ViewBuilder private func bundledButtons(_ info: PanelInfo, _ actions: [PanelSettingsPresentation.BundledAction]) -> some View {
        if actions.contains(.customize) {
            Button(loc("Customize")) { run { [model] in try await model.customize(info.name) } }
                .accessibilityIdentifier("panel-settings-customize")
        }
        if actions.contains(.compare) {
            Button(loc("Compare…")) { comparing = PanelCompareModel(store: store, panel: info.name) }
                .accessibilityIdentifier("panel-settings-compare")
        }
        if actions.contains(.reset) {
            Button(loc("Reset to Bundled…"), role: .destructive) { confirmsReset = true }
                .accessibilityIdentifier("panel-settings-reset-bundled")
                .confirmationDialog(
                    Text(verbatim: PanelSettingsPresentation.resetTitle(PanelSettingsPresentation.title(of: info))),
                    isPresented: $confirmsReset, titleVisibility: .visible
                ) {
                    Button(loc("Reset to Bundled"), role: .destructive) { run { [model] in try await model.resetToBundled(info.name) } }
                        .accessibilityIdentifier("panel-reset-confirm")
                    Button(loc("Cancel"), role: .cancel) {}
                } message: {
                    Text(verbatim: PanelSettingsPresentation.resetMessage)
                }
        }
    }

    private var settings: PanelSettingsValues { store.panelSettings(for: model.scope) }
    private var canSet: Bool { editable && store.canSetPanelSettings(in: model.scope) }

    /// A host or bundled panel's page in a project's settings.
    private var inProject: Bool {
        if case .hostPanel = model.scope { return true }
        return false
    }

    private func refresh(_ info: PanelInfo) -> some View {
        // Read live: a write's new value arrives by the store's event or answer (a refusal leaves the old one shown).
        let set = PanelSettingsPresentation.overrides(info.name, in: model.scope, settings: settings)
        return Section {
            Picker(loc("While hidden"), selection: Binding<PanelRefreshMode?>(
                get: { set.refresh },
                set: { mode in run { [model] in try await model.setRefresh(info.name, mode) } }
            )) {
                Text(verbatim: PanelSettingsPresentation.defaultModeTitle(info, scope: model.scope, settings: settings)).tag(PanelRefreshMode?.none)
                ForEach(PanelRefreshMode.allCases, id: \.self) { mode in
                    Text(verbatim: PanelSettingsPresentation.modeTitle(mode)).tag(PanelRefreshMode?.some(mode))
                }
            }
            .disabled(!canSet)
            .accessibilityIdentifier("panel-settings-refresh")
            Picker(loc("Refresh every"), selection: Binding<Int?>(
                get: { set.every },
                set: { seconds in run { [model] in try await model.setInterval(info.name, seconds) } }
            )) {
                Text(verbatim: PanelSettingsPresentation.defaultIntervalTitle(info, scope: model.scope, settings: settings)).tag(Int?.none)
                ForEach(PanelSettingsPresentation.intervalChoices(current: set.every), id: \.self) { seconds in
                    Text(verbatim: PanelSettingsPresentation.interval(seconds)).tag(Int?.some(seconds))
                }
            }
            .disabled(!canSet)
            .accessibilityIdentifier("panel-settings-interval")
        } header: {
            Text(loc("Background refresh"))
        } footer: {
            Text(verbatim: PanelSettingsText.refreshFooter(model.scope, hasProjectFiles: settings.hasProjectFiles))
        }
    }

    private func lastRun(_ info: PanelInfo) -> some View {
        Section {
            Text(verbatim: PanelSettingsPresentation.lastRunSummary(info.lastRun))
                .accessibilityIdentifier("panel-settings-last-run")
            // What the author should fix that didn't stop the run (#1478): undeclared verbs, unknown capability names.
            ForEach(Array((info.lastRun?.warnings ?? []).enumerated()), id: \.offset) { index, warning in
                Label {
                    Text(verbatim: warning).accessibilityIdentifier("panel-settings-warning-\(index)")
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            if PanelSettingsPresentation.hasOutput(info.lastRun) {
                Button(loc("Show Output")) { showsOutput = true }.accessibilityIdentifier("panel-settings-show-output")
            }
        } header: {
            Text(loc("Last run"))
        }
        .sheet(isPresented: $showsOutput) {
            if let run = info.lastRun { PanelSettingsOutput(run: run) }
        }
    }

    private func sourceText(_ info: PanelInfo) -> String {
        let source = switch info.source {
        case .bundled: loc("Bundled")
        case .host: loc("This Mac")
        case .project: loc("This project")
        default: loc("Unknown")
        }
        switch info.shadows {
        case .bundled?: return loc("\(source), replaces the bundled one")
        case .host?: return loc("\(source), replaces This Mac's")
        default: return source
        }
    }
}

/// The last run's standard error (`panel-settings-output`), monospaced and selectable.
private struct PanelSettingsOutput: View {
    let run: PanelLastRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: PanelSettingsPresentation.output(of: run))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("panel-settings-output")
            }
            .navigationTitle(loc("Output"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(loc("Done")) { dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("panel-settings-output-done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 320)
        #endif
    }
}

private func loc(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
