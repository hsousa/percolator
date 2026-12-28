import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents for the picked host (#457): each provider the host lists, whether it runs and why not, its binary
/// path (written with `host.setSetting`; the daemon re-checks the providers), Check Again (`providers.check`) and the way
/// to its accounts, and the host default model, effort and mode new agents start with (#668; Default = the CLI's own,
/// named when known). The unavailable-provider banner's Open Settings lands here, scrolled to the agent's provider
/// (`AppModel.settingsAgentProvider`).
struct AgentsPane: View {
    let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor
    @State private var checking = false

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        let settings = host.store.hostSettings
        let model = AgentsPaneModel(providers: host.store.providers, binaryPaths: settings?.binaryPaths, agentDefaults: settings?.agentDefaults)
        HostSettingsPaneShell(paneID: "agents-pane", loadingID: "agents-loading", isLoading: model.isLoading, editor: editor) {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        HStack {
                            Text("Percolator looks for each agent's CLI on your login shell's PATH, or at the path you set here.")
                                .foregroundStyle(.secondary)
                            Spacer()
                            checkButton
                        }
                        if let note = AgentDefaultsPresentation.legacyNote(settings?.legacyAgentDefaults) {
                            Text(verbatim: note)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("agents-legacy-note")
                        }
                    }
                    ForEach(model.rows) { row in providerSection(row).id(row.id) }
                    CompactionHostSection(host: host, editor: editor, readOnly: readOnly)
                    IssuePromptHostSection(host: host, editor: editor, readOnly: readOnly)
                    SpawnPlanHostSection(host: host, editor: editor, readOnly: readOnly)
                    KeepAwakeHostSection(host: host, editor: editor, readOnly: readOnly)
                    BrowserSleepHostSection(host: host, editor: editor, readOnly: readOnly)
                }
                .formStyle(.grouped)
                .onAppear { reveal(proxy) }
                .onChange(of: app.settingsAgentProvider) { reveal(proxy) }
            }
        }
    }

    private var checkButton: some View {
        Button {
            Task { @MainActor in
                checking = true
                defer { checking = false }
                do { try await host.store.checkProviders() } catch { editor.refuse(ErrorMessage.text(for: error), resetControls: false) }
            }
        } label: {
            if checking { ProgressView().controlSize(.small) } else { Text("Check Again") }
        }
        .disabled(checking)
        .accessibilityIdentifier("agents-check-again")
    }

    private func providerSection(_ row: AgentsPaneModel.Row) -> some View {
        Section {
            LabeledContent("Status") {
                Label {
                    Text(verbatim: row.status)
                } icon: {
                    Image(systemName: row.available ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(row.available ? Color.statusSuccess : Color.statusError)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("agents-status-\(row.id.rawValue)")
            }
            if let searched = row.searched {
                LabeledContent("Searched") {
                    Text(verbatim: searched)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("agents-searched-\(row.id.rawValue)")
                }
            }
            if let key = row.binaryPathKey {
                BinaryPathField(value: row.binaryPath, id: "agents-binary-path-\(row.id.rawValue)", editable: !readOnly) { text in
                    Task { await editor.set(key, AgentsPaneModel.value(forPath: text), readOnly: readOnly) }
                    return true
                }
            }
            if let defaults = row.agentDefaults { defaultPickers(row, defaults: defaults) }
            Button("Manage Accounts…") { app.settingsTab = .accounts }
                .accessibilityIdentifier("agents-manage-accounts-\(row.id.rawValue)")
        } header: {
            Text(verbatim: row.name)
        } footer: {
            if row.agentDefaults != nil {
                Text("New agents start with these unless their project or the agent picks otherwise. Default leaves it to the CLI.")
            }
        }
    }

    /// The host default pickers (#668): each Default entry names the CLI's own value; a model the catalog doesn't list
    /// says so.
    @ViewBuilder
    private func defaultPickers(_ row: AgentsPaneModel.Row, defaults: AgentSettings) -> some View {
        let info = host.store.settingsProvider(for: row.id)
        let catalog = host.store.modelCatalog(for: row.id)
        let choices = AgentDefaultsPresentation.Choices(provider: info, catalog: catalog, current: defaults)
        let cli = AgentDefaultsPresentation.cliDefault(row.id, hostSettings: host.store.hostSettings, catalog: catalog)
        defaultPicker("Default Model", field: .model, row: row, value: defaults.model, values: choices.models.map(\.value), choices: choices, cli: cli)
        if let refused = AgentDefaultsPresentation.refusedNote(
            defaults.model, provider: row.id, hostSettings: host.store.hostSettings, providerName: row.name
        ) {
            Label(refused, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.statusError)
                .accessibilityIdentifier("agents-default-model-refused-\(row.id.rawValue)")
        } else if let note = AgentDefaultsPresentation.notOfferedNote(defaults.model, catalog: catalog, providerName: row.name) {
            Label(note, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.statusWaitingText)
                .accessibilityIdentifier("agents-default-model-not-offered-\(row.id.rawValue)")
        }
        defaultPicker("Default Effort", field: .effort, row: row, value: defaults.effort, values: choices.efforts, choices: choices, cli: cli)
        defaultPicker(
            "Default Permission Mode", field: .permissionMode, row: row, value: defaults.permissionMode, values: choices.modes, choices: choices,
            cli: cli)
        if let warning = AgentDefaultsPresentation.unattendedNote(defaults.permissionMode, providerInfo: info) {
            Label(warning, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.statusWaitingText)
                .accessibilityIdentifier("agents-default-mode-unattended-\(row.id.rawValue)")
        }
    }

    @ViewBuilder
    private func defaultPicker(
        _ title: LocalizedStringKey, field: HostSettingKey.AgentDefaultField, row: AgentsPaneModel.Row, value: String?, values: [String],
        choices: AgentDefaultsPresentation.Choices, cli: AgentSettings
    ) -> some View {
        let key = HostSettingKey.agentDefault(row.id, field)
        let id = switch field {
        case .model: "agents-default-model-\(row.id.rawValue)"
        case .effort: "agents-default-effort-\(row.id.rawValue)"
        case .permissionMode: "agents-default-mode-\(row.id.rawValue)"
        }
        let selection = Binding<String?>(
            get: { value },
            set: { [editor, readOnly] picked in Task { await editor.set(key, AgentsPaneModel.value(forDefault: picked), readOnly: readOnly) } }
        )
        Picker(title, selection: selection) {
            Text(verbatim: choices.cliDefaultLabel(field, cli: cli)).foregroundStyle(.secondary).tag(String?.none)
            ForEach(values, id: \.self) { item in Text(verbatim: choices.label(field, item)).tag(String?.some(item)) }
        }
        .disabled(readOnly)
        .accessibilityIdentifier(id)
        if let note = AgentDefaultsPresentation.notAppliedNote(field, row.agentDefaults ?? AgentSettings(), providerInfo: host.store.settingsProvider(for: row.id)) {
            Label(note, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.statusWaitingText)
                .accessibilityIdentifier("\(id)-not-applied")
        }
    }

    /// Scrolls to the provider the banner asked for, once.
    private func reveal(_ proxy: ScrollViewProxy) {
        guard let provider = app.settingsAgentProvider else { return }
        app.settingsAgentProvider = nil
        Task { @MainActor in proxy.scrollTo(provider, anchor: .top) }
    }
}

/// A provider's binary path: committed on submit or focus loss, never replaced while being edited (`TextDraft`).
private struct BinaryPathField: View {
    let value: String
    let id: String
    let editable: Bool
    let commit: (String) -> Bool
    @State private var draft: TextDraft
    @FocusState private var focused: Bool

    init(value: String, id: String, editable: Bool, commit: @escaping (String) -> Bool) {
        self.value = value
        self.id = id
        self.editable = editable
        self.commit = commit
        _draft = State(initialValue: TextDraft(value))
    }

    var body: some View {
        TextField("Binary path", text: $draft.text, prompt: Text("Found on PATH"))
            .focused($focused)
            .disabled(!editable)
            .accessibilityIdentifier(id)
            .onSubmit { flush() }
            .onChange(of: value) { draft.reseed(to: value, isEditing: focused) }
            .onChange(of: focused) { if !focused { flush() } }
            .onDisappear { flush() }
    }

    private func flush() {
        guard editable, let text = draft.committable else { return }
        if commit(text) { draft.markCommitted() }
    }
}
