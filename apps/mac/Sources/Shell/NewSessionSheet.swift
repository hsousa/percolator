import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// New Session, prompt first (#209): the prompt leads, the name and branch are optional (they come from the prompt),
/// then the workspace (a new worktree's branch and base, or an existing branch) and the account. ⌘↩ creates, Esc
/// cancels. The rules and texts live in `NewSessionHints`.
struct NewSessionSheet: View {
    private typealias WorkspaceChoice = NewSessionHints.WorkspaceChoice
    private typealias BranchList = NewSessionHints.BranchList

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    let project: Project
    let host: HostScope
    /// The created session and the prompt that was sent with it (nil: none).
    let onCreated: (CreatedSession, String?) -> Void
    @State private var prompt: String
    @State private var name = ""
    @State private var choice = WorkspaceChoice.projectDefault
    @State private var branch = ""
    /// The From picker's pick; nil until the branch list loads (the daemon's configured base then).
    @State private var base: String?
    /// The Existing branch picker's pick; nil while nothing can be picked.
    @State private var existing: String?
    @State private var branches = BranchList.loading
    /// The provider that runs the session and its account (System is `default` / `default:<provider>`, always explicit):
    /// starts at the project's default while its provider is available, else Claude, with the project's account if it
    /// is that provider's, else the provider's global default, else System.
    @State private var target: ProviderAccountChoice
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var hints: NewSessionHints
    @FocusState private var promptFocused: Bool

    /// `providers`, `accounts` and `globalDefaults` are the daemon's when the sheet opens: a default whose account is gone
    /// starts on System instead. `initialPrompt` fills the prompt field (the unavailable-provider banner's last prompt, #235).
    init(
        project: Project, host: HostScope, providers: [ProviderInfo], accounts: [Account],
        globalDefaults: [ProviderID: AccountID], initialPrompt: String = "",
        onCreated: @escaping (CreatedSession, String?) -> Void
    ) {
        self.project = project
        self.host = host
        self.onCreated = onCreated
        self._prompt = State(initialValue: initialPrompt)
        self._hints = State(initialValue: NewSessionHints(isGitRepository: project.isGitRepository))
        // Through `State(initialValue:)`: assigning the property itself in init doesn't replace the wrapper's initial value
        // (SDK 27's `@State` macro).
        self._target = State(initialValue: ProviderAccountChoices.newSessionSelection(
            project: project, providers: providers, accounts: accounts, globalDefaults: globalDefaults))
    }

    var body: some View {
        Form {
            Section { promptRows }
            Section {
                nameRows
                workspaceRows
                if offersAccountPicker {
                    ProviderAccountPicker(
                        title: "Account", id: "new-session-account", groups: accountGroups, selection: $target,
                        onSetUp: { app.openAgentsSettings(host: host.ref, provider: $0, open: openSettings) })
                        .transition(.opacity)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.statusError)
                    .transition(.opacity)
                    .accessibilityIdentifier("new-session-error")
            }
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: choice)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hints.workspaceHint)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hints.nameHint)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hints.branchCaption)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: branchProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: promptProblem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: branches.error)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: offersAccountPicker)
        // The picked provider went away, or the providers arrived after the sheet opened: start again from the opening
        // choice for the new list.
        .onChange(of: availableProviders) { previous, available in
            guard !available.isEmpty, previous.isEmpty || !available.contains(where: { $0.id == target.provider }) else { return }
            target = openingChoice
        }
        .onChange(of: query) { errorMessage = nil }
        .task(id: query) { await refreshPreview(query) }
        .task { await loadBranches() }
        // One mechanism: `defaultFocus` gives the prompt the sheet's initial focus when it appears (macOS 13+), with
        // no timing; an `onAppear` assignment can run before the sheet's window takes key and be lost.
        .defaultFocus($promptFocused, true)
        .frame(width: 520)
        .navigationTitle("New Session in \(project.name)")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .accessibilityIdentifier("new-session-cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { create() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canCreate)
                    .help("Create the session (⌘↩)")
                    .accessibilityIdentifier("new-session-create")
            }
        }
    }

    // MARK: Rows

    @ViewBuilder private var promptRows: some View {
        TextField("Prompt", text: $prompt, axis: .vertical)
            .lineLimit(4...10)
            .focused($promptFocused)
            .accessibilityIdentifier("new-session-prompt")
        if let promptProblem {
            caption(promptProblem, id: "new-session-prompt-error", isError: true)
        }
    }

    @ViewBuilder private var nameRows: some View {
        TextField("Name", text: $name, prompt: Text(hints.namePlaceholder))
            .accessibilityIdentifier("new-session-name")
        if let nameHint = hints.nameHint {
            caption(nameHint, id: "new-session-name-hint")
        }
    }

    @ViewBuilder private var workspaceRows: some View {
        Picker("Workspace", selection: $choice) {
            ForEach(NewSessionHints.choices(isGitRepository: project.isGitRepository), id: \.self) { choice in
                Text(title(for: choice)).tag(choice)
            }
        }
        .accessibilityIdentifier("new-session-workspace-picker")
        if let hint = hints.workspaceHint {
            caption(hint, id: "new-session-workspace-hint")
        }
        switch choice {
        case .newWorktree: newWorktreeRows
        case .existingBranch: existingBranchRows
        case .projectDefault, .root: EmptyView()
        }
    }

    @ViewBuilder private var newWorktreeRows: some View {
        TextField("Branch", text: $branch, prompt: Text(hints.branchPlaceholder))
            .accessibilityIdentifier("new-session-branch")
        if let branchProblem {
            caption(branchProblem, id: "new-session-branch-error", isError: true)
        } else if let branchCaption = hints.branchCaption {
            caption(branchCaption, id: "new-session-branch-hint")
        }
        Picker("From", selection: $base) {
            if base == nil { Text("Default").tag(String?.none) }
            ForEach(branches.baseChoices, id: \.self) { ref in
                Text(NewSessionHints.baseLabel(ref)).tag(String?.some(ref))
            }
        }
        .disabled(!branches.pickersEnabled)
        .accessibilityIdentifier("new-session-base")
        branchesError
    }

    @ViewBuilder private var existingBranchRows: some View {
        // A Menu of Buttons, not a Picker: a menu Picker on macOS ignores `.disabled` on its items, so a checked-out
        // branch would be choosable; a disabled Button is a disabled menu item. `pick` refuses one anyway.
        LabeledContent("Branch") {
            Menu(NewSessionHints.existingMenuTitle(existing)) {
                ForEach(branches.existingChoices) { entry in
                    Button {
                        existing = branches.pick(entry.name) ?? existing
                    } label: {
                        let title = NewSessionHints.existingLabel(entry, projectPath: project.path)
                        if entry.name == existing { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                    .disabled(!entry.isSelectable)
                }
            }
            .fixedSize()
            .disabled(!branches.pickersEnabled)
            .accessibilityIdentifier("new-session-existing-branch")
        }
        if branches.error == nil {
            caption(NewSessionHints.existingBranchCaption, id: "new-session-existing-hint")
        }
        branchesError
    }

    @ViewBuilder private var branchesError: some View {
        if let error = branches.error {
            caption(error, id: "new-session-branches-error", isError: true)
        }
    }

    private func caption(_ text: String, id: String, isError: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(isError ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
            .transition(.opacity)
            .accessibilityIdentifier(id)
    }

    private func title(for choice: WorkspaceChoice) -> String {
        switch choice {
        case .projectDefault: "Project default"
        case .root: "Project folder"
        case .newWorktree: "New worktree"
        case .existingBranch: "Existing branch"
        }
    }

    // MARK: State

    private var query: NewSessionHints.Query {
        .init(
            name: name, prompt: prompt, choice: choice, branch: branch, base: base, existing: existing,
            defaultWorkspace: project.settings?.defaultWorkspace)
    }

    private var availableProviders: [ProviderInfo] { host.store.providers.filter(\.available) }

    private var openingChoice: ProviderAccountChoice {
        ProviderAccountChoices.newSessionSelection(
            project: project, providers: host.store.providers, accounts: host.store.accounts,
            globalDefaults: host.store.defaultAccountIDs)
    }

    private var accountGroups: [ProviderAccountGroup] {
        ProviderAccountChoices.groups(
            providers: host.store.providers, accounts: host.store.accounts, globalDefaults: host.store.defaultAccountIDs,
            offersInherit: false, selection: target)
    }

    /// The picker is offered with two or more providers, or when the provider has accounts beyond System (or a stale
    /// account the selection still names).
    private var offersAccountPicker: Bool {
        let groups = accountGroups
        return groups.count > 1 || (groups.first?.rows.count ?? 0) > 1
    }

    private var branchProblem: String? { NewSessionHints.branchProblem(choice: choice, branch: branch) }

    private var promptProblem: String? { NewSessionHints.promptProblem(prompt) }

    /// The existing branch only while the list says it can be picked (one checked out elsewhere never is).
    private var pickedExisting: String? { existing.flatMap { branches.isSelectable($0) ? $0 : nil } }

    private var canCreate: Bool {
        NewSessionHints.canCreate(
            prompt: prompt, name: name, choice: choice, branch: branch, existing: pickedExisting, isCreating: isCreating)
    }

    /// Once, when the sheet opens. A failure disables only the From and Existing branch pickers.
    private func loadBranches() async {
        guard project.isGitRepository else { return }
        do {
            let list = BranchList.loaded(try await host.store.projectBranches(project.id))
            branches = list
            if base == nil { base = list.defaultBase }
            existing = list.reconciledExisting(existing)
        } catch {
            branches = .failed
        }
    }

    /// Debounced; `.task(id:)` cancels the previous run, and `hints` drops a result for a query that is no longer current.
    /// A failed preview only means the fallback texts.
    private func refreshPreview(_ query: NewSessionHints.Query) async {
        hints.begin(query)
        guard query.isPreviewable else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        let preview = try? await host.store.previewWorkspace(
            projectID: project.id, name: query.name, prompt: query.previewPrompt, workspace: query.workspace)
        guard !Task.isCancelled else { return }
        hints.record(preview, for: query)
    }

    /// The sheet stays open on a failure, with the error inline. `canCreate` (false while creating) makes a second ⌘↩
    /// a no-op.
    private func create() {
        guard canCreate else { return }
        isCreating = true
        let sent = NewSessionHints.promptToSend(prompt)
        let workspace = NewSessionHints.request(choice: choice, branch: branch, base: base, existing: pickedExisting)
        Task {
            do {
                let created = try await host.store.createSession(
                    projectID: project.id, name: name, prompt: sent, workspace: workspace,
                    // The account is sent explicitly (System included): nil would mean the project's default account.
                    accountID: target.accountID ?? Account.systemID(for: target.provider),
                    provider: NewSessionHints.providerToSend(target.provider, pickerShown: host.store.providers.count >= 2)
                )
                onCreated(created, sent)
                dismiss()
            } catch {
                errorMessage = ErrorMessage.text(for: error)
                isCreating = false
            }
        }
    }
}
