import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct NewSessionSheet: View {
    private enum WorkspaceChoice: Hashable { case projectDefault, root, newWorktree }

    @Environment(\.dismiss) private var dismiss
    let project: Project
    let host: HostScope
    let onCreated: (Session) -> Void
    @State private var name = ""
    @State private var choice = WorkspaceChoice.projectDefault
    @State private var branch = ""
    /// nil is Default. Starts at the project's default account.
    @State private var accountID: AccountID?
    @State private var isCreating = false
    @State private var errorMessage: String?

    /// `accounts` is the daemon's list when the sheet opens: a default whose account is gone starts on Default instead.
    init(project: Project, host: HostScope, accounts: [Account], onCreated: @escaping (Session) -> Void) {
        self.project = project
        self.host = host
        self.onCreated = onCreated
        self.accountID = project.defaultAccountID.flatMap { id in accounts.contains { $0.id == id } ? id : nil }
    }

    var body: some View {
        Form {
            TextField("Name", text: $name)
                .accessibilityIdentifier("new-session-name")
            Picker("Workspace", selection: $choice) {
                Text("Project default").tag(WorkspaceChoice.projectDefault)
                Text("Project folder").tag(WorkspaceChoice.root)
                if project.isGitRepository { Text("New worktree").tag(WorkspaceChoice.newWorktree) }
            }
            if choice == .newWorktree {
                TextField("Branch (optional)", text: $branch)
            }
            if !host.store.accounts.isEmpty || project.defaultAccountID != nil {
                AccountPicker(accounts: host.store.accounts, selection: $accountID)
                    .accessibilityIdentifier("account-picker")
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .navigationTitle("New Session in \(project.name)")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { create() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreating)
                    .accessibilityIdentifier("new-session-create")
            }
        }
    }

    private var workspace: WorkspaceRequest? {
        switch choice {
        case .projectDefault: nil
        case .root: .root
        case .newWorktree: .newWorktree(branch: branch.isEmpty ? nil : branch, baseRef: nil)
        }
    }

    private func create() {
        isCreating = true
        Task {
            do {
                let session = try await host.store.createSession(
                    projectID: project.id, name: name, workspace: workspace,
                    // Default is sent explicitly: nil would mean the project's default account.
                    accountID: accountID ?? Account.defaultID
                )
                onCreated(session)
                dismiss()
            } catch {
                errorMessage = UserMessage.text(for: error)
                isCreating = false
            }
        }
    }
}
