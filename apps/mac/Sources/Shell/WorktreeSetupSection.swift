import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What prepares and tears down the project's worktrees (#1375, ADR 0047), git projects only: `worktrees.setup.*` and
/// `worktrees.teardown.command` rows with their scope column, written to the User layer. Rules: Client
/// `WorktreeSetupSettings`.
struct WorktreeSetupSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let setup = WorktreeSetupSettings(project: project)
        Section {
            ScopedSettingRow(title: "Setup Command", key: .setupCommand, project: project, scene: scene, host: host, fixedSize: false) {
                SetupCommitField(project: project.id, save: save, title: "Setup Command", prompt: "npm ci", current: setup.command, multiline: true, id: "settings-worktree-setup-command") {
                    setup.commandWrite($0, baseline: $1, key: .setupCommand)
                }
            }
            .settingDetail { if setup.isWithheld(.setupCommand) { WithheldNote(id: "settings-worktree-setup-command-withheld") } }
            ScopedSettingRow(title: "Wait for Setup", key: .setupWait, project: project, scene: scene, host: host) {
                Toggle("Wait for Setup", isOn: Binding(get: { setup.wait }, set: { send(setup.write(.bool($0), key: .setupWait)) }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings-worktree-setup-wait")
            }
            ScopedSettingRow(title: "Copy Files", key: .setupCopy, project: project, scene: scene, host: host, fixedSize: false) {
                SetupCommitField(project: project.id, save: save, title: "Copy Files", prompt: ".env, config/*.local", current: setup.copyText, multiline: false, id: "settings-worktree-setup-copy") {
                    setup.listWrite($0, baseline: $1, key: .setupCopy)
                }
            }
            ScopedSettingRow(title: "Link Folders", key: .setupLink, project: project, scene: scene, host: host, fixedSize: false) {
                SetupCommitField(project: project.id, save: save, title: "Link Folders", prompt: "node_modules", current: setup.linkText, multiline: false, id: "settings-worktree-setup-link") {
                    setup.listWrite($0, baseline: $1, key: .setupLink)
                }
            }
            ScopedSettingRow(title: "Teardown Command", key: .teardownCommand, project: project, scene: scene, host: host, fixedSize: false) {
                SetupCommitField(
                    project: project.id, save: save, title: "Teardown Command", prompt: "docker compose down",
                    current: setup.teardownCommand, multiline: true, id: "settings-worktree-teardown-command"
                ) {
                    setup.commandWrite($0, baseline: $1, key: .teardownCommand)
                }
            }
            .settingDetail { if setup.isWithheld(.teardownCommand) { WithheldNote(id: "settings-worktree-teardown-command-withheld") } }
        } header: {
            Text("Worktree Setup")
        } footer: {
            Text("""
                Each new worktree gets the copied files and linked folders, then runs the setup command in its Setup \
                terminal. Wait for Setup holds the first prompt until the command succeeds. The teardown command runs \
                before a worktree is removed.
                """)
        }
    }

    /// Sends a row's edit; a refusal shows in the window's alert.
    private func send(_ write: SettingWrite?) {
        sendSetting(write, project: project.id, scene: scene, store: host.store)
    }

    /// A field's edit: false when refused (shown in the window's alert).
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

/// A command that won't run until the project's commands are trusted.
private struct WithheldNote: View {
    let id: String
    var body: some View {
        Label("Not run until this project’s commands are trusted.", systemImage: "exclamationmark.shield")
            .accessibilityIdentifier(id)
    }
}

/// A text field committed on Return or when it loses focus. `commit` gets the text and the baseline it was last seeded
/// or committed with (text still equal to it was not edited, so it never overwrites a value changed elsewhere) and
/// answers the write, if any; nothing to send, or a refused `save`, shows what applies again.
private struct SetupCommitField: View {
    let project: ProjectID
    let save: (SettingWrite) async -> Bool
    let title: LocalizedStringKey
    let prompt: String
    let current: String
    let multiline: Bool
    let id: String
    let commit: (_ text: String, _ baseline: String) -> SettingWrite?
    @State private var text = ""
    @State private var baseline = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(verbatim: prompt), axis: multiline ? .vertical : .horizontal)
            .lineLimit(multiline ? 1...6 : 1...1)
            .font(multiline ? .body.monospaced() : .body)
            .focused($focused)
            .onSubmit(send)
            .onChange(of: focused) { _, focused in if !focused { send() } }
            .onDisappear(perform: send)
            .onChange(of: current, initial: true) { _, current in
                guard !focused else { return }
                text = current
                baseline = current
            }
            // The form keeps this view across a project switch: an edit in progress never commits into the next project.
            .onChange(of: project) {
                text = current
                baseline = current
            }
            .accessibilityIdentifier(id)
    }

    private func send() {
        guard text != baseline else {
            text = current
            return
        }
        // A blur right after Return doesn't send it again.
        let sent = baseline
        baseline = text
        guard let write = commit(text, sent) else {
            reseed()
            return
        }
        Task {
            if await !save(write) { reseed() }
        }
    }

    /// Shows what applies now (kept while the person types again: only the baseline follows).
    private func reseed() {
        baseline = current
        if !focused { text = current }
    }
}
