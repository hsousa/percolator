import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What New Session on an issue starts with on the host (#1617, `sessions.issuePrompt`), in its settings page; hidden for a
/// host that doesn't know it.
struct HostIssuePromptSection: View {
    let host: HostConnection

    var body: some View {
        if let template = IssuePromptSetting(host: host.store.hostSettings).template {
            let store = host.store
            IssuePromptSection(template: template, scope: nil, id: "host-settings-issue-prompt") { text in
                try await store.setHostSetting(HostSettingKey.issuePrompt, IssuePromptSetting.hostValue(text))
            }
        }
    }
}

/// The project's own, written to the User layer, with where the one in force comes from.
struct ProjectIssuePromptSection: View {
    let host: HostConnection
    let project: Project

    /// A git project of a host that knows the setting, connected and not the demo.
    @MainActor static func shows(_ host: HostConnection, project: Project) -> Bool {
        project.isGitRepository && !host.isDemo && HostSettingsPageModel(host).showsHostSections
            && IssuePromptSetting(project: project).template != nil
    }

    var body: some View {
        let setting = IssuePromptSetting(project: project)
        let store = host.store
        IssuePromptSection(
            template: setting.template ?? IssuePrompt.defaultTemplate, scope: SettingScope(settings: project.settings, key: .issuePrompt),
            id: "project-settings-issue-prompt"
        ) { [id = project.id] text in
            if let write = setting.write(text) { _ = try await store.updateProjectSetting(id, write) }
        }
    }
}

/// Committed when the field is left (Return adds a line).
private struct IssuePromptSection: View {
    let template: String
    let scope: SettingScope?
    let id: String
    let write: @MainActor (String) async throws -> Void
    @State private var draft: TextDraft
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    init(template: String, scope: SettingScope?, id: String, write: @escaping @MainActor (String) async throws -> Void) {
        self.template = template
        self.scope = scope
        self.id = id
        self.write = write
        _draft = State(initialValue: TextDraft(template))
    }

    var body: some View {
        Section {
            TextField(text: $draft.text, prompt: Text(verbatim: IssuePrompt.defaultTemplate), axis: .vertical) {
                Text(verbatim: IssuePromptSetting.title)
            }
            .lineLimit(2...8)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused)
            .toolbar {
                if focused {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { focused = false }
                            .accessibilityIdentifier("\(id)-done")
                    }
                }
            }
            .onChange(of: template) { draft.reseed(to: template, isEditing: focused) }
            .onChange(of: focused) { if !focused { send() } }
            .onDisappear(perform: send)
            .accessibilityIdentifier(id)
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(Color.statusError)
                    .accessibilityIdentifier("\(id)-error")
            }
        } header: {
            Text(verbatim: IssuePromptSetting.title)
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(verbatim: IssuePromptSetting.detail)
                if let scope {
                    Label(scope.help, systemImage: scope.symbolName).accessibilityIdentifier(scope.accessibilityID)
                }
            }
        }
    }

    private func send() {
        guard let text = draft.committable else { return }
        draft.markCommitted()
        Task {
            do {
                try await write(text)
                errorMessage = nil
            } catch {
                draft.markRefused(keeping: template)
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
