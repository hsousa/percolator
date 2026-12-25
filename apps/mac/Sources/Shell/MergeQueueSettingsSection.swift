import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The project's merge queue settings (#1592, ADR 0061), git projects only: the commands with their scope column, and what the
/// person approved with Turn Off. Rules: Client `MergeQueueSettings`.
struct MergeQueueSettingsSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let settings = MergeQueueSettings(project: project, queue: host.store.mergeQueue(of: project.id))
        Section {
            command(
                settings, title: "Verify Command", prompt: MergeQueueWords.verifyPrompt(settings.consent), current: settings.verify, key: .mergeQueueVerify,
                id: "settings-merge-queue-verify")
            command(
                settings, title: "After Landing", prompt: "scripts/deploy.sh", current: settings.landed, key: .mergeQueueLanded,
                id: "settings-merge-queue-landed")
            if host.store.supportsProjectFolderUpdate {
                ScopedSettingRow(title: "Update Project Folder", key: .mergeQueueUpdatesFolder, project: project, scene: scene, host: host) {
                    Toggle("Update Project Folder", isOn: Binding(
                        get: { settings.updatesProjectFolder },
                        set: { isOn in
                            guard let write = settings.updatesFolderWrite(isOn) else { return }
                            Task { await save(write) }
                        }))
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("settings-merge-queue-update-folder")
                }
                .settingDetail {
                    if let difference = settings.branchDifference(.mergeQueueUpdatesFolder) {
                        Text(verbatim: MergeQueueWords.difference(difference)).accessibilityIdentifier("settings-merge-queue-update-folder-branch")
                    } else {
                        Text("Brings the project folder up to date after a landing, when nothing runs there and it has no work of its own.")
                    }
                }
            }
            if let consent = settings.consent {
                LabeledContent("Lands On") {
                    HStack(spacing: Spacing.m) {
                        ChangingValue(text: MergeQueueWords.target(consent.destination), id: "settings-merge-queue-target")
                            .help(consent.destination.url)
                        Button("Turn Off", role: .destructive) {
                            WorkspaceActions(store: host.store, scene: scene).mergeQueue { [id = project.id] in
                                try await $0.forgetMergeQueueConsent(id)
                            }
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("settings-merge-queue-turn-off")
                    }
                }
                .settingDetail {
                    Text(verbatim: MergeQueueWords.commands(consent))
                        .accessibilityIdentifier("settings-merge-queue-approved")
                }
                .transition(.opacity)
            }
        } header: {
            Text("Merge Queue")
        } footer: {
            Text(settings.method.map { $0 != .queue } == true
                ? "Not used: this project’s work lands another way."
                : settings.consent == nil
                ? "Off until you allow the first session that asks to land its work. The verify command must pass before anything is pushed. Shared commands are read from the branch work lands on."
                : "The verify command must pass before anything is pushed. Shared commands are read from the branch work lands on. Turning the queue off lands nothing until you allow it again.")
        }
    }

    private func command(
        _ settings: MergeQueueSettings, title: LocalizedStringKey, prompt: String, current: String, key: ProjectSettingKey, id: String
    ) -> some View {
        ScopedSettingRow(title: title, key: key, project: project, scene: scene, host: host, fixedSize: false) {
            SetupCommitField(project: project.id, save: save, title: title, prompt: prompt, current: current, multiline: true, id: id) {
                settings.commandWrite($0, baseline: $1, key: key)
            }
        }
        .settingDetail {
            if settings.isWithheld(key) {
                WithheldNote(id: "\(id)-withheld")
            } else if let difference = settings.branchDifference(key) {
                Text(verbatim: MergeQueueWords.difference(difference)).accessibilityIdentifier("\(id)-branch")
            }
        }
    }

    /// A field's edit: false when refused (shown in the window's alert).
    @discardableResult
    private func save(_ write: SettingWrite) async -> Bool {
        do {
            _ = try await host.store.updateProjectSetting(project.id, write)
            return true
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return false
        }
    }
}
