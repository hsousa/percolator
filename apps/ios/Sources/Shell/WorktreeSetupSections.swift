import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What prepares and tears down a project's worktrees (#1375, ADR 0047), sections of its settings page: the
/// `worktrees.setup.*` and `worktrees.teardown.command` rows, each with where its value comes from, written to the User
/// layer. Rules: Client `WorktreeSetupSettings`.
struct WorktreeSetupSections: View {
    let host: HostConnection
    let project: Project
    /// The last refusal and the row whose edit it refused.
    @State private var refusal: (key: ProjectSettingKey, message: String)?
    @State private var writes = 0

    /// A git project of a daemon that has the keys, the host connected and not the demo.
    @MainActor static func shows(_ host: HostConnection, project: Project) -> Bool {
        WorktreeSetupSettings.shows(project) && !host.isDemo && HostSettingsPageModel(host).showsHostSections
    }

    var body: some View {
        let setup = WorktreeSetupSettings(project: project)
        let settings = project.settings
        row("Worktree Setup", key: .setupCommand, settings: settings, withheld: setup.isWithheld(.setupCommand),
            detail: "Each new worktree gets the copied files and linked folders, then runs this command in its Setup terminal.") {
            SetupField(save: save, prompt: "Setup command, e.g. npm ci", current: setup.command, multiline: true, id: "worktree-setup-command") {
                setup.commandWrite($0, baseline: $1, key: .setupCommand)
            }
            Toggle("Wait for Setup", isOn: Binding(get: { setup.wait }, set: { send(setup.write(.bool($0), key: .setupWait)) }))
                .accessibilityIdentifier("worktree-setup-wait")
        }
        row("Copy Files", key: .setupCopy, settings: settings, detail: "Ignored files copied from the project, comma-separated.") {
            SetupField(save: save, prompt: ".env, config/*.local", current: setup.copyText, multiline: false, id: "worktree-setup-copy") {
                setup.listWrite($0, baseline: $1, key: .setupCopy)
            }
        }
        row("Link Folders", key: .setupLink, settings: settings, detail: "Folders linked to the project’s own, comma-separated.") {
            SetupField(save: save, prompt: "node_modules", current: setup.linkText, multiline: false, id: "worktree-setup-link") {
                setup.listWrite($0, baseline: $1, key: .setupLink)
            }
        }
        row("Teardown Command", key: .teardownCommand, settings: settings, withheld: setup.isWithheld(.teardownCommand),
            detail: "Runs before a worktree is removed.") {
            SetupField(save: save, prompt: "docker compose down", current: setup.teardownCommand, multiline: true, id: "worktree-teardown-command") {
                setup.commandWrite($0, baseline: $1, key: .teardownCommand)
            }
        }
    }

    /// A row as its own section: the title, the control, then where the value comes from and any note.
    private func row(
        _ title: LocalizedStringKey, key: ProjectSettingKey, settings: ProjectSettings?, withheld: Bool = false,
        detail: LocalizedStringKey? = nil, @ViewBuilder control: () -> some View
    ) -> some View {
        let scope = SettingScope(settings: settings, key: key)
        return Section {
            control()
        } header: {
            Text(title)
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                if let detail { Text(detail) }
                Label(scope.help, systemImage: scope.symbolName)
                    .accessibilityIdentifier(scope.accessibilityID)
                if key == .setupCommand {
                    let wait = SettingScope(settings: settings, key: .setupWait)
                    Label("Wait for Setup: \(wait.help)", systemImage: wait.symbolName)
                        .accessibilityIdentifier(wait.accessibilityID)
                }
                if let refusal, refusal.key == key || (key == .setupCommand && refusal.key == .setupWait) {
                    Text(verbatim: refusal.message).foregroundStyle(.red).accessibilityIdentifier("worktree-setup-error")
                }
                if withheld {
                    Label("Not run until this project’s commands are trusted.", systemImage: "exclamationmark.shield")
                        .accessibilityIdentifier("worktree-setup-withheld-\(key.rawValue)")
                }
            }
        }
    }

    /// A toggle's edit; a refusal shows under its row.
    private func send(_ write: SettingWrite?) {
        guard let write else { return }
        Task { _ = await save(write) }
    }

    /// Sends `write`; false when refused (shown under its row). A later edit's answer replaces an earlier one's.
    private func save(_ write: SettingWrite) async -> Bool {
        writes += 1
        let mine = writes
        do {
            _ = try await host.store.updateProjectSetting(project.id, write)
            if mine == writes { refusal = nil }
            return true
        } catch {
            if mine == writes { refusal = (write.key, ErrorMessage.text(for: error)) }
            return false
        }
    }
}

/// A text field committed on Return or when it loses focus. `commit` gets the text and the baseline it was last seeded
/// or committed with (text still equal to it was not edited, so it never overwrites a value changed elsewhere) and
/// answers the write, if any; nothing to send, or a refused `save`, shows what applies again.
private struct SetupField: View {
    let save: (SettingWrite) async -> Bool
    let prompt: String
    let current: String
    let multiline: Bool
    let id: String
    let commit: (_ text: String, _ baseline: String) -> SettingWrite?
    @State private var text = ""
    @State private var baseline = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(text: $text, prompt: Text(verbatim: prompt), axis: multiline ? .vertical : .horizontal) { EmptyView() }
            .lineLimit(multiline ? 1...6 : 1...1)
            .font(multiline ? .body.monospaced() : .body)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused)
            .toolbar {
                // Return is a newline in a multiline field: Done ends the edit (and commits it).
                if multiline && focused {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { focused = false }
                            .accessibilityIdentifier("worktree-setup-keyboard-done")
                    }
                }
            }
            .onSubmit(send)
            .onChange(of: focused) { _, focused in if !focused { send() } }
            .onDisappear(perform: send)
            .onChange(of: current, initial: true) { _, current in
                guard !focused else { return }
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
