import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Remote's Name (#974): what the picked host calls itself, shown by paired devices and in pairing links.
/// Committed on Return, focus loss or when the pane goes away (`host.setSetting`); empty goes back to the computer's
/// name. Hidden until the host says its name.
struct HostNameSection: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        if let name = host.store.hostSettings?.name {
            Section {
                HostNameField(value: name, editable: !readOnly) { text in
                    let editor = editor, editable = !readOnly, store = host.store
                    guard await editor.set(HostSettingKey.hostName, .string(text), readOnly: !editable) else { return nil }
                    return store.hostSettings?.name
                }
                .id(editor.refreshToken)
            } footer: {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Paired devices show this name. Leave it empty to use the computer's name.")
                    if let message = editor.errorMessage {
                        Text(verbatim: message)
                            .foregroundStyle(.statusError)
                            .accessibilityIdentifier("remote-host-name-error")
                    }
                }
            }
        }
    }
}

/// Keeps its own draft (`TextDraft`) and follows the host's name only while the person hasn't changed the text.
struct HostNameField: View {
    let value: String
    let editable: Bool
    /// Sends the text; answers the host's name afterwards, nil when it was refused.
    let commit: (String) async -> String?
    @State private var draft: TextDraft
    @FocusState private var focused: Bool

    init(value: String, editable: Bool, commit: @escaping (String) async -> String?) {
        self.value = value
        self.editable = editable
        self.commit = commit
        _draft = State(initialValue: TextDraft(value))
    }

    var body: some View {
        TextField("Name", text: $draft.text)
            .focused($focused)
            .disabled(!editable)
            .accessibilityIdentifier("remote-host-name")
            .onSubmit { flush() }
            .onChange(of: value) { draft.reseed(to: value, isEditing: focused) }
            .onChange(of: focused) { if !focused { flush() } }
            .onDisappear { flush() }
    }

    private func flush() {
        guard editable, let text = draft.committable else { return }
        draft.markCommitted()
        Task {
            // Text that changes nothing publishes nothing: show the name the host kept.
            if let kept = await commit(text) { draft = Self.settled(draft, sent: text, kept: kept) }
        }
    }

    /// The draft once the host took `sent` and calls itself `kept`.
    static func settled(_ draft: TextDraft, sent: String, kept: String) -> TextDraft {
        // The host trims what it stores; `kept` may still be the old name when the report is behind the answer, which
        // `reseed` then follows.
        let read = sent.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.text == sent && (read.isEmpty || read == kept) ? TextDraft(kept) : draft
    }
}
