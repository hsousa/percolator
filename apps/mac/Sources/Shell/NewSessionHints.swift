import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What the New Session sheet says and decides: the hints and placeholders from the daemon's preview (last result
/// wins), the branch pickers' entries, the built-ins refused as a first prompt, and the request it sends. Pure state, so
/// the fallbacks and the rules are unit-testable; the view only binds to it.
struct NewSessionHints: Equatable {
    enum WorkspaceChoice: Hashable { case projectDefault, root, newWorktree, existingBranch }

    /// What a preview is asked for; a result only counts for the query that is current when it arrives.
    struct Query: Hashable {
        var name: String
        /// Trimmed: only what the daemon names from (it trims too), so whitespace edits don't re-preview.
        var prompt: String
        var choice: WorkspaceChoice
        var branch: String
        var base: String?
        var existing: String?

        init(
            name: String, prompt: String = "", choice: WorkspaceChoice, branch: String = "", base: String? = nil,
            existing: String? = nil
        ) {
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            self.choice = choice
            self.branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
            self.base = base
            self.existing = existing
        }

        /// The placeholder name comes from the prompt: there is one and no name is typed.
        var needsName: Bool { name.isEmpty && !prompt.isEmpty }

        /// Only what the sheet can show: the project default (its hint), a new worktree with no branch typed (the
        /// branch placeholder), or a prompt with no name (the name placeholder). A branch the client flags is never sent.
        var isPreviewable: Bool {
            switch choice {
            case .projectDefault: true
            case .newWorktree: branch.isEmpty || (needsName && NewSessionHints.branchProblem(choice: choice, branch: branch) == nil)
            case .root: needsName
            case .existingBranch: needsName && existing != nil
            }
        }

        var workspace: WorkspaceRequest? { NewSessionHints.request(choice: choice, branch: branch, base: base, existing: existing) }

        /// The prompt the preview names from; nil when there is none.
        var previewPrompt: String? { prompt.isEmpty ? nil : prompt }
    }

    /// The project's branches for the From and Existing branch pickers, loaded once when the sheet opens.
    enum BranchList: Equatable {
        case loading
        case loaded(ProjectBranches)
        /// The list couldn't be read: only the two branch pickers are disabled.
        case failed

        struct Entry: Equatable, Identifiable {
            let name: String
            /// The worktree path holding it (the project folder included); nil when it is free.
            let checkedOutIn: String?
            var isSelectable: Bool { checkedOutIn == nil }
            var id: String { name }
        }

        var pickersEnabled: Bool {
            if case .loaded = self { return true }
            return false
        }

        var error: String? { self == .failed ? NewSessionHints.branchesError : nil }

        /// The configured base (the From picker's start); nil until loaded, so the daemon's own default applies.
        var defaultBase: String? {
            guard case .loaded(let list) = self else { return nil }
            return list.defaultBase
        }

        /// The From picker: the configured base first, then the local branches.
        var baseChoices: [String] {
            guard case .loaded(let list) = self else { return [] }
            return [list.defaultBase] + list.branches.map(\.name).filter { $0 != list.defaultBase }
        }

        /// The Existing branch picker: every local branch; one checked out somewhere is listed but not selectable.
        var existingChoices: [Entry] {
            guard case .loaded(let list) = self else { return [] }
            return list.branches.map { Entry(name: $0.name, checkedOutIn: $0.checkedOutIn) }
        }

        /// The first branch that can be picked (the picker's start).
        var defaultExisting: String? { existingChoices.first(where: \.isSelectable)?.name }

        func isSelectable(_ name: String) -> Bool { existingChoices.contains { $0.name == name && $0.isSelectable } }

        /// What choosing `name` in the menu picks: the branch, or nil for one that can't be picked (checked out elsewhere,
        /// or not in the list), so it is never sent.
        func pick(_ name: String) -> String? { isSelectable(name) ? name : nil }

        /// The pick once this list is in: kept while it can still be picked, else reset (nil) and replaced by the first
        /// branch that can be (nil when none).
        func reconciledExisting(_ current: String?) -> String? {
            if let current, isSelectable(current) { return current }
            return defaultExisting
        }
    }

    static let branchFallback = "Branch (optional)"
    static let nameFallback = "Name"
    static let newWorktreeHint = "Creates a new worktree"
    static let projectFolderHint = "Uses the project folder"
    static let autoNameHint = "Named from your prompt in a few seconds. Type a name to keep your own."
    static let autoBranchCaption = "Renamed from your prompt."
    static let existingBranchCaption = "Checked out in a new worktree. The branch keeps its name."
    static let branchesError = "Couldn't list branches"
    /// The composer's own commands: they act on a running session, so they can't be a first prompt.
    static let builtInCommands = ComposerCommands.builtIn

    let isGitRepository: Bool
    private(set) var query: Query?
    private(set) var preview: WorkspacePreview?

    init(isGitRepository: Bool) {
        self.isGitRepository = isGitRepository
    }

    /// The Workspace picker's entries: a new worktree and an existing branch only for a git repository.
    static func choices(isGitRepository: Bool) -> [WorkspaceChoice] {
        isGitRepository ? [.projectDefault, .root, .newWorktree, .existingBranch] : [.projectDefault, .root]
    }

    /// The branch is trimmed here, so what is validated and what is sent are the same value. `base` is the From
    /// picker's pick (nil: the daemon's configured base); `existing` the Existing branch picker's (nil: nothing to send,
    /// and `canCreate` is false).
    static func request(choice: WorkspaceChoice, branch: String, base: String?, existing: String?) -> WorkspaceRequest? {
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice {
        case .projectDefault: return nil
        case .root: return .root
        case .newWorktree: return .newWorktree(branch: branch.isEmpty ? nil : branch, baseRef: base)
        case .existingBranch: return existing.map { .existingBranch(name: $0) }
        }
    }

    /// Why the typed branch can't be used, for a new worktree only; an empty (or blank) branch is fine, the daemon
    /// derives one.
    static func branchProblem(choice: WorkspaceChoice, branch: String) -> String? {
        guard choice == .newWorktree else { return nil }
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return BranchNameRules.violation(trimmed)?.description
    }

    /// Why the prompt can't start a session: it is one of the composer's built-ins (matched as the composer does: the
    /// text starts with `/`, the first word is the name, ignoring case). Any other `/command`, a path such as `/usr/bin`,
    /// or text with a leading space is sent as typed.
    static func promptProblem(_ prompt: String) -> String? {
        guard prompt.hasPrefix("/") else { return nil }
        let word = prompt.dropFirst().prefix { !$0.isWhitespace }.lowercased()
        guard builtInCommands.contains(word) else { return nil }
        return "/\(word) only works in a running session."
    }

    /// The prompt as typed (the daemon sends it unchanged), or nil when there is no text.
    static func promptToSend(_ prompt: String) -> String? {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt
    }

    /// A prompt or a name, no refused prompt, no bad branch, a picked branch for an existing branch, and nothing in
    /// flight (so a second ⌘↩ does nothing).
    static func canCreate(prompt: String, name: String, choice: WorkspaceChoice, branch: String, existing: String?, isCreating: Bool) -> Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (promptToSend(prompt) != nil || hasName) && !isCreating
            && promptProblem(prompt) == nil
            && branchProblem(choice: choice, branch: branch) == nil
            && (choice != .existingBranch || existing != nil)
    }

    // MARK: Provider

    /// The providers the host can run, in the host's order; the picker is offered with two or more.
    static func availableProviders(_ providers: [ProviderInfo]) -> [ProviderInfo] { providers.filter(\.available) }

    /// The provider the sheet opens on: the project's default while it is available, else Claude while it is, else the
    /// first available one; Claude when none is listed (a host that hasn't reported its providers).
    static func initialProvider(projectDefault: ProviderID?, available: [ProviderInfo]) -> ProviderID {
        if let projectDefault, available.contains(where: { $0.id == projectDefault }) { return projectDefault }
        if available.isEmpty || available.contains(where: { $0.id == .claude }) { return .claude }
        return available[0].id
    }

    /// The provider once the available list changed from `previous` to `available`: kept while it is still available
    /// (or nothing is listed); otherwise, and when the list first arrives after the sheet opened (`previous` empty), the
    /// opening choice (`initialProvider`) for the new list.
    static func reseededProvider(
        current: ProviderID, projectDefault: ProviderID?, previous: [ProviderInfo], available: [ProviderInfo]
    ) -> ProviderID {
        guard !available.isEmpty else { return current }
        guard previous.isEmpty || !available.contains(where: { $0.id == current }) else { return current }
        return initialProvider(projectDefault: projectDefault, available: available)
    }

    /// The accounts of one provider.
    static func accounts(for provider: ProviderID, in accounts: [Account]) -> [Account] {
        ProviderAccounts.accounts(for: provider, in: accounts)
    }

    /// The project's default account, only while it applies to `provider`: the daemon skips one that belongs to another
    /// provider (`default` always applies). One no account matches (removed) is kept, so the picker can warn about it.
    static func applicableProjectDefault(provider: ProviderID, projectDefault: AccountID?, accounts: [Account]) -> AccountID? {
        ProviderAccounts.applicableProjectDefault(projectDefault, for: provider, in: accounts)
    }

    /// The account the sheet starts on for `provider`: the project's default if it applies, else that provider's global
    /// default (`defaultAccountIDs`), as an entry tag; an account that isn't among the provider's starts on Default (nil).
    static func accountSelection(
        provider: ProviderID, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], accounts: [Account]
    ) -> AccountID? {
        let listed = Self.accounts(for: provider, in: accounts)
        let applicable = applicableProjectDefault(provider: provider, projectDefault: projectDefault, accounts: accounts)
        return AccountPickerModel.newSessionSelection(
            projectDefault: applicable, globalDefault: globalDefaults[provider], accounts: listed)
    }

    /// Whether the account picker is offered for `provider`, judged on that provider's accounts and defaults.
    static func offersAccountChoice(
        provider: ProviderID, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], accounts: [Account]
    ) -> Bool {
        AccountPickerModel.offersChoice(
            accounts: Self.accounts(for: provider, in: accounts),
            projectDefault: applicableProjectDefault(provider: provider, projectDefault: projectDefault, accounts: accounts),
            globalDefault: globalDefaults[provider])
    }

    /// The provider to send: explicit when the picker is shown or it isn't Claude, else nil (a single-provider host's
    /// wire is unchanged).
    static func providerToSend(_ provider: ProviderID, pickerShown: Bool) -> ProviderID? {
        pickerShown || provider != .claude ? provider : nil
    }

    /// The Existing branch menu's title: the picked branch, else "None".
    static func existingMenuTitle(_ existing: String?) -> String { existing ?? "None" }

    /// The From picker's label for a ref.
    static func baseLabel(_ ref: String) -> String { ref }

    /// The Existing branch picker's label: a branch in use says where.
    static func existingLabel(_ entry: BranchList.Entry, projectPath: String) -> String {
        guard let path = entry.checkedOutIn else { return entry.name }
        let held = URL(fileURLWithPath: path).standardizedFileURL.path
        let project = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        let place = held == project ? "the project folder" : URL(fileURLWithPath: path).lastPathComponent
        return "\(entry.name) — checked out in \(place)"
    }

    /// The query changed. The last result stays until the next one lands (no flicker), except when nothing can be
    /// previewed or the branch changed (the old result echoes a branch that is no longer typed).
    mutating func begin(_ query: Query) {
        let previous = self.query
        self.query = query
        if !query.isPreviewable || previous?.branch != query.branch { preview = nil }
    }

    /// A result (nil: the request failed). One for a query that is no longer current is dropped.
    mutating func record(_ preview: WorkspacePreview?, for query: Query) {
        guard query == self.query else { return }
        self.preview = preview
    }

    /// The caption under the Workspace picker: for Project default only. A project that isn't a git repository is
    /// always the folder, preview or not.
    var workspaceHint: String? {
        guard (query?.choice ?? .projectDefault) == .projectDefault else { return nil }
        if let preview {
            return preview.kind == .worktree ? Self.newWorktreeHint : Self.projectFolderHint
        }
        return isGitRepository ? nil : Self.projectFolderHint
    }

    /// The branch field's placeholder: the branch the daemon would use, else the generic one (also while there is
    /// neither a name nor a prompt: the branch comes from them).
    var branchPlaceholder: String {
        guard let query, !query.name.isEmpty || !query.prompt.isEmpty,
              let preview, preview.kind == .worktree, let branch = preview.branch, !branch.isEmpty else { return Self.branchFallback }
        return branch
    }

    /// The Name field's placeholder: the name the daemon would give (references applied), else the prompt's excerpt,
    /// else "Name".
    var namePlaceholder: String {
        guard let query, !query.prompt.isEmpty else { return Self.nameFallback }
        if let name = preview?.name, !name.isEmpty { return name }
        return PromptExcerpt.make(query.prompt)
    }

    /// Under the Name field while the daemon will rename the session from the prompt (none once a name is typed).
    var nameHint: String? {
        guard let query, query.needsName, preview?.autoNamed == true else { return nil }
        return Self.autoNameHint
    }

    /// Under the Branch field: a new worktree whose branch nobody typed is renamed with the session.
    var branchCaption: String? {
        guard let query, query.needsName, query.choice == .newWorktree, query.branch.isEmpty,
              let preview, preview.autoNamed == true else { return nil }
        guard let directory = preview.directoryName, !directory.isEmpty else { return Self.autoBranchCaption }
        return "\(Self.autoBranchCaption) Folder: \(directory)"
    }
}
