import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Session naming for the picked host: whether the daemon names sessions, the models it tries (in order), the
/// naming instructions and the reference patterns. Writes go through `host.setSetting` (`setHostSetting`); the new value
/// arrives by the `host.settings` event, so the controls always show what the host holds. Text (instructions, a model or
/// pattern being typed) is committed on submit or focus loss and never replaced while the user has changed it
/// (`TextDraft`).
struct SessionNamingPane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor
    @State private var newModel = ""
    @State private var newReference = ""

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        let model = SessionNamingPaneModel(settings: host.store.hostSettings)
        HostSettingsPaneShell(
            paneID: "session-naming-pane", loadingID: "session-naming-loading", isLoading: model.isLoading, editor: editor
        ) {
            form(model, editable: !readOnly)
        }
    }

    private func form(_ model: SessionNamingPaneModel, editable: Bool) -> some View {
        Form {
            Section {
                Toggle("Name sessions automatically", isOn: Binding(
                    get: { model.enabled },
                    set: { apply(.setEnabled($0), model, editable: editable) }
                ))
                .disabled(!editable)
                .accessibilityIdentifier("session-naming-enabled")
            } footer: {
                Text("The daemon names a new session from its first prompt.")
            }
            modelsSection(model, editable: editable, listEditable: editable && !editor.isWriting)
            Section {
                InstructionsField(value: model.instructions, editable: editable) {
                    apply(.setInstructions($0), model, editable: editable)
                }
            } header: {
                Text("Instructions")
            } footer: {
                Text("Extra guidance for the naming model, up to 4096 bytes. Empty uses the built-in prompt.")
            }
            referencesSection(model, editable: editable, listEditable: editable && !editor.isWriting)
        }
        .formStyle(.grouped)
    }

    /// `listEditable`: `editable` and no write in flight (list edits build on the last rendered list).
    private func modelsSection(_ model: SessionNamingPaneModel, editable: Bool, listEditable: Bool) -> some View {
        Section {
            ForEach(model.models) { row in modelRow(row, model, editable: editable, listEditable: listEditable) }
            if model.showsAppleUnavailable {
                Text(verbatim: SessionNamingPaneModel.appleUnavailableText)
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("session-naming-apple-unavailable")
            }
            if model.canAddModel {
                addRow(
                    "Add a model id", text: $newModel, id: "session-naming-model-add", enabled: listEditable,
                    blank: model.refusal(for: .addModel(newModel)) == .emptyModel
                ) {
                    apply(.addModel(newModel), model, editable: editable) { newModel = "" }
                }
            }
        } header: {
            Text("Models")
        } footer: {
            Text("Tried in order until one answers. Anything you add is passed to the provider as a model id.")
        }
    }

    private func modelRow(
        _ row: SessionNamingPaneModel.ModelRow, _ model: SessionNamingPaneModel, editable: Bool, listEditable: Bool
    ) -> some View {
        HStack {
            if row.isUnavailable {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name)
                    .foregroundStyle(row.isEnabled ? .primary : .secondary)
                    .accessibilityIdentifier(row.accessibilityID)
                if let builtIn = row.builtIn {
                    Text(verbatim: builtIn.subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if row.isEnabled {
                iconButton("chevron.up", "Move up", id: "\(row.accessibilityID)-up", enabled: listEditable && row.canMoveUp) {
                    apply(.moveModel(row.index, up: true), model, editable: editable)
                }
                iconButton("chevron.down", "Move down", id: "\(row.accessibilityID)-down", enabled: listEditable && row.canMoveDown) {
                    apply(.moveModel(row.index, up: false), model, editable: editable)
                }
            }
            if let builtIn = row.builtIn {
                Toggle(isOn: Binding(
                    get: { row.isEnabled },
                    set: { apply(.setBuiltIn(builtIn, enabled: $0), model, editable: editable) }
                )) { Text(verbatim: row.name) }
                    .labelsHidden()
                    .disabled(!listEditable)
                    .accessibilityIdentifier(builtIn.toggleID)
            } else {
                iconButton("minus.circle", "Remove", id: "session-naming-model-remove-\(row.index)", enabled: listEditable && row.canRemove) {
                    apply(.removeModel(row.index), model, editable: editable)
                }
            }
        }
    }

    private func referencesSection(_ model: SessionNamingPaneModel, editable: Bool, listEditable: Bool) -> some View {
        Section {
            ForEach(Array(model.references.enumerated()), id: \.offset) { index, pattern in
                HStack {
                    Text(verbatim: pattern).font(.body.monospaced()).accessibilityIdentifier("session-naming-reference-\(index)")
                    Spacer()
                    iconButton("minus.circle", "Remove", id: "session-naming-reference-remove-\(index)", enabled: listEditable) {
                        apply(.removeReference(index), model, editable: editable)
                    }
                }
            }
            if model.canAddReference {
                addRow(
                    "Add a pattern, e.g. #(?<id>\\d+)", text: $newReference, id: "session-naming-references", enabled: listEditable,
                    blank: model.refusal(for: .addReference(newReference)) == .emptyReference, monospaced: true
                ) {
                    apply(.addReference(newReference), model, editable: editable) { newReference = "" }
                }
            }
        } header: {
            Text("References")
        } footer: {
            Text("Regular expressions that pull an issue or ticket reference out of a prompt. Each needs a named group (?<id>…).")
        }
    }

    private func iconButton(_ symbol: String, _ label: LocalizedStringKey, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
            .disabled(!enabled)
            .accessibilityIdentifier(id)
    }

    private func addRow(
        _ prompt: LocalizedStringKey, text: Binding<String>, id: String, enabled: Bool, blank: Bool, monospaced: Bool = false,
        submit: @escaping () -> Void
    ) -> some View {
        HStack {
            TextField(text: text, prompt: Text(prompt)) { Text(prompt) }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(monospaced ? .body.monospaced() : .body)
                .onSubmit(submit)
                .disabled(!enabled)
                .accessibilityIdentifier(id)
            Button("Add", action: submit)
                .disabled(!enabled || blank)
                .accessibilityIdentifier("\(id)-button")
        }
    }

    /// Checks the edit against the host's current values, then sends it; a client-side refusal shows its message and
    /// leaves the controls on the host's values. `onSuccess` runs once the host took the write.
    /// Returns false when it was refused (nothing sent). A refusal that `keepsDraft` (instructions over the limit) shows
    /// its message without resetting the controls, so the typed text survives.
    @discardableResult
    private func apply(
        _ edit: SessionNamingPaneModel.Edit, _ model: SessionNamingPaneModel, editable: Bool, onSuccess: (() -> Void)? = nil
    ) -> Bool {
        let write: SessionNamingPaneModel.Write
        do {
            write = try model.write(for: edit)
        } catch let refusal as SessionNamingPaneModel.Refusal {
            editor.refuse(refusal.message, resetControls: !refusal.keepsDraft)
            return false
        } catch {
            return false
        }
        let editor = editor
        Task {
            if await editor.set(write.key, write.value, readOnly: !editable) { onSuccess?() }
        }
        return true
    }
}

/// The instructions field (a multi-line `TextField`; Return commits, Option-Return adds a line): keeps its own draft (`TextDraft`), commits on focus loss or when the pane goes away, and
/// follows the host's value only while the user hasn't changed the text.
private struct InstructionsField: View {
    let value: String
    let editable: Bool
    /// True when the text was handed to the host (false = refused client-side: the draft stays dirty).
    let commit: (String) -> Bool
    @State private var draft: TextDraft
    @FocusState private var focused: Bool

    init(value: String, editable: Bool, commit: @escaping (String) -> Bool) {
        self.value = value
        self.editable = editable
        self.commit = commit
        _draft = State(initialValue: TextDraft(value))
    }

    var body: some View {
        TextField(text: $draft.text, prompt: Text("e.g. Use the ticket number as the branch prefix"), axis: .vertical) {
            Text("Instructions")
        }
        .labelsHidden()
        .lineLimit(3...10)
        .focused($focused)
        .disabled(!editable)
        .accessibilityIdentifier("session-naming-instructions")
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
