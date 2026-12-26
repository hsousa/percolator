import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents: what New Session on an issue starts with on this host (#1617, `sessions.issuePrompt`). Hidden for a
/// daemon that doesn't know it. Rules: Client `IssuePromptSetting`.
struct IssuePromptHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        if let template = IssuePromptSetting(host: host.store.hostSettings).template {
            Section {
                IssuePromptField(value: template, editable: !readOnly) { text in
                    Task { await editor.set(HostSettingKey.issuePrompt, IssuePromptSetting.hostValue(text), readOnly: readOnly) }
                }
                .settingDetail { Text(verbatim: IssuePromptSetting.detail) }
            } header: {
                Text(verbatim: IssuePromptSetting.title)
            }
        }
    }
}

/// Commits on Return and when the field is left; ⌥Return adds a line.
private struct IssuePromptField: View {
    let value: String
    let editable: Bool
    let commit: (String) -> Void
    @State private var draft: TextDraft
    @FocusState private var focused: Bool

    init(value: String, editable: Bool, commit: @escaping (String) -> Void) {
        self.value = value
        self.editable = editable
        self.commit = commit
        _draft = State(initialValue: TextDraft(value))
    }

    var body: some View {
        TextField(text: $draft.text, prompt: Text(verbatim: IssuePrompt.defaultTemplate), axis: .vertical) {
            Text(verbatim: IssuePromptSetting.title)
        }
        .labelsHidden()
        .lineLimit(2...8)
        .focused($focused)
        .disabled(!editable)
        .accessibilityIdentifier("agents-issue-prompt")
        .onSubmit { flush() }
        .onChange(of: value) { draft.reseed(to: value, isEditing: focused) }
        .onChange(of: focused) { if !focused { flush() } }
        .onDisappear { flush() }
    }

    private func flush() {
        guard editable, let text = draft.committable else { return }
        commit(text)
        draft.markCommitted()
    }
}
