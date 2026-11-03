import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Fork from Here (#147): Same workspace or New worktree, a name (pre-filled "<source> fork") and, for a new worktree, a
/// branch (placeholder from the daemon's derivation, checked like New Session's). ⌘↩ forks, Esc cancels; errors stay
/// inline. Rules in `ForkSessionForm`.
struct ForkSessionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: ForkRequest
    let host: HostScope
    let onForked: (CreatedSession) -> Void
    @State private var form: ForkSessionForm

    init(request: ForkRequest, host: HostScope, isGitRepository: Bool, onForked: @escaping (CreatedSession) -> Void) {
        self.request = request
        self.host = host
        self.onForked = onForked
        // Through `State(initialValue:)` (SDK 27's `@State` macro ignores a plain assignment in init).
        self._form = State(initialValue: ForkSessionForm(defaultName: request.defaultName, isGitRepository: isGitRepository))
    }

    var body: some View {
        Form {
            Section {
                if form.choices.count > 1 {
                    LabeledContent("Workspace") {
                        ControlGroup {
                            choiceButton(.same, title: "Same workspace", id: "fork-workspace-same")
                            choiceButton(.newWorktree, title: "New worktree", id: "fork-workspace-worktree")
                        }
                        .fixedSize()
                    }
                }
                TextField("Name", text: $form.name)
                    .accessibilityIdentifier("fork-name")
                if form.choice == .newWorktree {
                    TextField("Branch", text: $form.branch, prompt: Text(form.branchPlaceholder))
                        .accessibilityIdentifier("fork-branch")
                        .transition(.opacity)
                    if let problem = form.branchProblem {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.statusError)
                            .transition(.opacity)
                            .accessibilityIdentifier("fork-branch-error")
                    }
                }
            } footer: {
                Text("Starts a new session from this point. This one stays as it is.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage = form.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.statusError)
                    .transition(.opacity)
                    .accessibilityIdentifier("fork-error")
            }
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: form.choice)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: form.branchProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: form.errorMessage)
        .onChange(of: form.name) { form.errorMessage = nil }
        .onChange(of: form.branch) { form.errorMessage = nil }
        .onChange(of: form.choice) { form.errorMessage = nil }
        .task(id: form.trimmedName) { await refreshPlaceholder(form.trimmedName) }
        .task { await loadBranches() }
        .interactiveDismissDisabled(form.isForking)
        .frame(width: 460)
        .navigationTitle("Fork Session")
        // `.contain`: the id names the sheet without overriding its fields' own ids.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("fork-sheet")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(form.isForking)
                    .accessibilityIdentifier("fork-cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Fork") { fork() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!form.canFork)
                    .help("Fork the session (⌘↩)")
                    .accessibilityIdentifier("fork-confirm")
            }
        }
    }

    /// One segment: a button per choice (each keeps its own accessibility id, which a segmented `Picker` doesn't).
    private func choiceButton(_ choice: ForkSessionForm.Choice, title: LocalizedStringKey, id: String) -> some View {
        Button { form.choice = choice } label: { Text(title) }
            .tint(form.choice == choice ? .accentColor : nil)
            .accessibilityAddTraits(form.choice == choice ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    /// Debounced; `.task(id:)` cancels the previous run. A failed preview leaves the placeholder empty (Fork then needs a
    /// typed branch).
    private func refreshPlaceholder(_ name: String) async {
        guard form.isGitRepository, !name.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        let preview = try? await host.store.previewWorkspace(
            projectID: request.projectID, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        guard !Task.isCancelled else { return }
        form.setBranchPlaceholder(preview?.branch ?? "", forName: name)
    }

    /// Once, when the sheet opens; a failure only means existing branches aren't flagged here (the daemon still refuses).
    private func loadBranches() async {
        guard form.isGitRepository, let list = try? await host.store.projectBranches(request.projectID) else { return }
        form.existingBranches = Set(list.branches.map(\.name))
    }

    private func fork() {
        guard let params = form.params(for: request) else { return }
        form.isForking = true
        Task {
            do {
                let created = try await host.store.forkSession(params)
                onForked(created)
                dismiss()
            } catch {
                form.failed(error)
            }
        }
    }
}
