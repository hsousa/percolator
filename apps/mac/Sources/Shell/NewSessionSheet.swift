import PercolatorClient
import PercolatorProtocol
import SwiftUI

struct NewSessionSheet: View {
    private enum WorkspaceChoice: Hashable { case projectDefault, root, newWorktree }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let onCreated: (Session) -> Void
    @State private var name = ""
    @State private var choice = WorkspaceChoice.projectDefault
    @State private var branch = ""
    @State private var isCreating = false
    @State private var errorMessage: String?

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
                let session = try await app.store.createSession(projectID: project.id, name: name, workspace: workspace)
                onCreated(session)
                dismiss()
            } catch {
                errorMessage = UserMessage.text(for: error)
                isCreating = false
            }
        }
    }
}
