import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Rename Session (#209): the name, and for a worktree session on a branch the branch too. ⌘↩ saves, Esc cancels. The
/// rules live in `RenameSessionModel`; a refusal shows inline and the sheet stays open.
struct RenameSessionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let host: HostScope
    @State private var model: RenameSessionModel
    @FocusState private var nameFocused: Bool

    init(session: Session, host: HostScope) {
        self.host = host
        self._model = State(initialValue: RenameSessionModel(session: session))
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $model.name)
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityIdentifier("rename-session-name")
                if model.hasBranchField {
                    TextField("Branch", text: $model.branch)
                        .onSubmit(save)
                        .accessibilityIdentifier("rename-session-branch")
                    if let problem = model.branchProblem {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.statusError)
                            .transition(.opacity)
                            .accessibilityIdentifier("rename-session-branch-problem")
                    }
                }
            }
            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.statusError)
                    .transition(.opacity)
                    .accessibilityIdentifier("rename-session-error")
            }
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.branchProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.errorMessage)
        .defaultFocus($nameFocused, true)
        .frame(width: 420)
        .navigationTitle("Rename Session")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .accessibilityIdentifier("rename-session-cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canSave)
                    .accessibilityIdentifier("rename-session-save")
            }
        }
    }

    /// Cancel while saving does not cancel the save: the rename still lands, on purpose.
    private func save() {
        guard let params = model.beginSave() else { return }
        Task {
            do {
                try await host.store.renameSession(params.sessionID, name: params.name, branch: params.branch)
                dismiss()
            } catch {
                model.fail(error)
            }
        }
    }
}
