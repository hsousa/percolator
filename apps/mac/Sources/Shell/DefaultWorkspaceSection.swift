import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What New Session's "Project default" makes (#874), git projects only: `sessions.defaultWorkspace` with its scope
/// column. Rules: Client `DefaultWorkspaceSetting`.
struct DefaultWorkspaceSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let setting = DefaultWorkspaceSetting(project: project)
        Section {
            ScopedSettingRow(title: "Workspace", key: .defaultWorkspace, project: project, scene: scene, host: host) {
                Picker("Workspace", selection: Binding(get: { setting.choice }, set: { pick(setting.write($0)) })) {
                    ForEach(DefaultWorkspaceSetting.choices, id: \.value) { choice in
                        Text(verbatim: choice.title).tag(choice.value)
                    }
                }
                .accessibilityIdentifier("settings-new-session-workspace")
            }
            let issuePrompt = IssuePromptSetting(project: project)
            if let template = issuePrompt.template {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ScopedSettingRow(title: "Issue prompt", key: .issuePrompt, project: project, scene: scene, host: host, fixedSize: false) {
                        SetupCommitField(
                            project: project.id, save: save, title: "Issue prompt", prompt: IssuePrompt.defaultTemplate, current: template,
                            multiline: true, id: "settings-issue-prompt"
                        ) { text, _ in issuePrompt.write(text) }
                    }
                }
                .settingDetail { Text(verbatim: IssuePromptSetting.detail) }
            }
        } header: {
            Text("New Sessions")
        } footer: {
            Text("What New Session's Project default makes: a new worktree, or a session in the project folder.")
        }
    }

    private func save(_ write: SettingWrite) async -> Bool {
        do {
            try await host.store.updateProjectSetting(project.id, write)
            return true
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return false
        }
    }

    private func pick(_ write: SettingWrite?) {
        sendSetting(write, project: project.id, scene: scene, store: host.store)
    }
}
