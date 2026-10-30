import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct NewSessionSheet: View {
    private typealias WorkspaceChoice = NewSessionHints.WorkspaceChoice

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let project: Project
    let host: HostScope
    let onCreated: (Session) -> Void
    @State private var name = ""
    @State private var choice = WorkspaceChoice.projectDefault
    @State private var branch = ""
    /// nil is Default. Starts at the project's default account, else the global default.
    @State private var accountID: AccountID?
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var hints: NewSessionHints
    private let globalDefault: AccountID?

    /// `accounts` and `globalDefault` are the daemon's when the sheet opens: a default whose account is gone starts on
    /// Default instead.
    init(
        project: Project, host: HostScope, accounts: [Account], globalDefault: AccountID?,
        onCreated: @escaping (Session) -> Void
    ) {
        self.project = project
        self.host = host
        self.globalDefault = globalDefault
        self.onCreated = onCreated
        self._hints = State(initialValue: NewSessionHints(isGitRepository: project.isGitRepository))
        // Through `State(initialValue:)`: an optional `@State` has an implicit nil initial value, and assigning the
        // property itself in init doesn't replace it (SDK 27's `@State` macro), so the sheet would always open on Default.
        self._accountID = State(initialValue: AccountPickerModel.newSessionSelection(
            projectDefault: project.defaultAccountID, globalDefault: globalDefault, accounts: accounts))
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
            .accessibilityIdentifier("new-session-workspace-picker")
            if let hint = hints.workspaceHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("new-session-workspace-hint")
            }
            if choice == .newWorktree {
                TextField("Branch", text: $branch, prompt: Text(hints.branchPlaceholder))
                    .accessibilityIdentifier("new-session-branch")
                if let branchProblem {
                    Text(branchProblem)
                        .font(.caption)
                        .foregroundStyle(.statusError)
                        .transition(.opacity)
                        .accessibilityIdentifier("new-session-branch-error")
                }
            }
            if AccountPickerModel.offersChoice(
                accounts: host.store.accounts, projectDefault: project.defaultAccountID, globalDefault: globalDefault) {
                AccountPicker(accounts: host.store.accounts, selection: $accountID)
                    .accessibilityIdentifier("account-picker")
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.statusError)
                    .transition(.opacity)
            }
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hints.workspaceHint)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: branchProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
        .onChange(of: query) { errorMessage = nil }
        .task(id: query) { await refreshPreview(query) }
        .frame(width: 420)
        .navigationTitle("New Session in \(project.name)")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { create() }
                    .disabled(!NewSessionHints.canCreate(name: name, choice: choice, branch: branch, isCreating: isCreating))
                    .accessibilityIdentifier("new-session-create")
            }
        }
    }

    private var query: NewSessionHints.Query { .init(name: name, choice: choice, branch: branch) }

    private var branchProblem: String? { NewSessionHints.branchProblem(choice: choice, branch: branch) }

    private var workspace: WorkspaceRequest? { NewSessionHints.request(choice: choice, branch: branch) }

    /// Debounced; `.task(id:)` cancels the previous run, and `hints` drops a result for a query that is no longer current.
    /// A failed preview only means the fallback texts.
    private func refreshPreview(_ query: NewSessionHints.Query) async {
        hints.begin(query)
        guard query.isPreviewable else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        let preview = try? await host.store.previewWorkspace(projectID: project.id, name: query.name, workspace: query.workspace)
        guard !Task.isCancelled else { return }
        hints.record(preview, for: query)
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
