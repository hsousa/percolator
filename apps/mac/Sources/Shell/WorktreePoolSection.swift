import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The project's worktree pool (#750, ADR 0015), git projects only: `worktrees.reuse` rows with their scope column, the
/// live free/held counts, and Empty Pool (asks first). Rules and wording: Client `WorktreePoolSettings`.
struct WorktreePoolSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @State private var confirmingEmpty = false
    /// The wipe field's text: the applied list until edited, committed on Return or when the field loses focus.
    @State private var wipe = ""
    /// The text the field was last seeded or committed with: text still equal to it was not edited, so it never
    /// overwrites a list changed elsewhere (same rule as the project name field).
    @State private var wipeBaseline = ""
    @FocusState private var wipeFocused: Bool

    var body: some View {
        let pool = WorktreePoolSettings(project: project)
        Section {
            ScopedSettingRow(title: "Reuse Worktrees", key: .reuseWorktrees, project: project, scene: scene, host: host) {
                Toggle("Reuse Worktrees", isOn: Binding(
                    get: { pool.enabled }, set: { send(pool.write(.bool($0), key: .reuseWorktrees)) }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings-worktree-reuse")
            }
            ScopedSettingRow(title: "Free Worktrees Kept", key: .poolMaxFree, project: project, scene: scene, host: host) {
                // The row hides control labels, so the value is its own visible text beside the stepper.
                HStack(spacing: Spacing.s) {
                    Text(verbatim: pool.maxFree.formatted())
                        .monospacedDigit()
                        .accessibilityIdentifier("settings-worktree-max-free-value")
                    Stepper(value: Binding(get: { pool.maxFree }, set: { send(pool.write(.int($0), key: .poolMaxFree)) }),
                            in: WorktreePoolSettings.maxFreeRange) {
                        Text(verbatim: pool.maxFree.formatted())
                    }
                    .accessibilityIdentifier("settings-worktree-max-free")
                    .accessibilityValue(Text(verbatim: pool.maxFree.formatted()))
                }
            }
            ScopedSettingRow(title: "Prune After Days Unused", key: .poolIdleDays, project: project, scene: scene, host: host) {
                // The row hides control labels, so the value is its own visible text beside the stepper.
                HStack(spacing: Spacing.s) {
                    Text(verbatim: pool.idleDays.formatted())
                        .monospacedDigit()
                        .accessibilityIdentifier("settings-worktree-idle-days-value")
                    Stepper(value: Binding(get: { pool.idleDays }, set: { send(pool.write(.int($0), key: .poolIdleDays)) }),
                            in: WorktreePoolSettings.idleDaysRange) {
                        Text(verbatim: pool.idleDays.formatted())
                    }
                    .accessibilityIdentifier("settings-worktree-idle-days")
                    .accessibilityValue(Text(verbatim: pool.idleDays.formatted()))
                }
            }
            ScopedSettingRow(title: "Wipe on Reuse", key: .poolWipe, project: project, scene: scene, host: host, fixedSize: false) {
                TextField("Wipe on Reuse", text: $wipe, prompt: Text(verbatim: "*.profraw, build/*.log"))
                    .focused($wipeFocused)
                    .onSubmit { commitWipe(pool) }
                    .onChange(of: wipeFocused) { _, focused in if !focused { commitWipe(pool) } }
                    .onDisappear { commitWipe(pool) }
                    .onChange(of: pool.wipeText, initial: true) { _, current in
                        guard !wipeFocused else { return }
                        wipe = current
                        wipeBaseline = current
                    }
                    .accessibilityIdentifier("settings-worktree-wipe")
            }
            LabeledContent("In the Pool") {
                HStack(spacing: Spacing.m) {
                    Text(verbatim: pool.countText)
                        .id(pool.countText)
                        .accessibilityIdentifier("settings-worktree-counts")
                    Button("Empty Pool…") { confirmingEmpty = true }
                        .disabled(!pool.canEmpty)
                        .accessibilityIdentifier("settings-worktree-empty")
                    EmptyScopeCell()
                }
            }
        } header: {
            Text("Worktree Pool")
        } footer: {
            Text("New worktrees reuse released folders, so build caches stay warm. Wipe on Reuse deletes the ignored files matching these patterns each time a folder is reused.")
        }
        .confirmationDialog(pool.confirmTitle, isPresented: $confirmingEmpty) {
            Button("Empty Pool", role: .destructive) {
                perform(scene) { [store = host.store, id = project.id] in _ = try await store.emptyWorktreePool(id) }
            }
            .accessibilityIdentifier("settings-worktree-empty-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: pool.confirmMessage)
        }
    }

    private func commitWipe(_ pool: WorktreePoolSettings) {
        guard let write = pool.wipeWrite(wipe, baseline: wipeBaseline) else {
            // Untouched, or the same list: show what applies now.
            wipe = pool.wipeText
            wipeBaseline = pool.wipeText
            return
        }
        // A blur right after Return doesn't send it again.
        wipeBaseline = wipe
        send(write)
    }

    /// Sends a row's edit; a refusal shows in the window's alert.
    private func send(_ write: SettingWrite?) {
        sendSetting(write, project: project.id, scene: scene, store: host.store)
    }
}
