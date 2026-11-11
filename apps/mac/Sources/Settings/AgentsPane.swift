import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents for the picked host (#457): each provider the host lists, whether it runs and why not, its binary
/// path (written with `host.setSetting`; the daemon re-checks the providers), Check Again (`providers.check`) and the way
/// to its accounts. The unavailable-provider banner's Open Settings lands here, scrolled to the agent's provider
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
        let model = AgentsPaneModel(providers: host.store.providers, binaryPaths: host.store.hostSettings?.binaryPaths)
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
                    }
                    ForEach(model.rows) { row in providerSection(row).id(row.id) }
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
            Button("Manage Accounts…") { app.settingsTab = .accounts }
                .accessibilityIdentifier("agents-manage-accounts-\(row.id.rawValue)")
        } header: {
            Text(verbatim: row.name)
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
