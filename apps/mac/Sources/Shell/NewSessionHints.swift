import Foundation
import PercolatorProtocol

/// What the New Session sheet says about the workspace the daemon would make: the hint under the picker and the
/// branch field's placeholder. Pure state, so the fallbacks and the last-result-wins rule are unit-testable.
struct NewSessionHints: Equatable {
    enum WorkspaceChoice: Hashable { case projectDefault, root, newWorktree }

    /// What a preview is asked for; a result only counts for the query that is current when it arrives.
    struct Query: Hashable {
        var name: String
        var choice: WorkspaceChoice
        var branch: String

        init(name: String, choice: WorkspaceChoice, branch: String) {
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.choice = choice
            self.branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Only what the sheet can show: the project default (its hint), or a new worktree with no branch typed (the
        /// placeholder). The name doesn't matter for the kind, so an empty one is previewed too.
        var isPreviewable: Bool {
            switch choice {
            case .projectDefault: true
            case .newWorktree: branch.isEmpty
            case .root: false
            }
        }

        var workspace: WorkspaceRequest? { NewSessionHints.request(choice: choice, branch: branch) }
    }

    static let branchFallback = "Branch (optional)"
    static let newWorktreeHint = "Creates a new worktree"
    static let projectFolderHint = "Uses the project folder"

    let isGitRepository: Bool
    private(set) var query: Query?
    private(set) var preview: WorkspacePreview?

    init(isGitRepository: Bool) {
        self.isGitRepository = isGitRepository
    }

    /// The branch is trimmed here, so what is validated and what is sent are the same value.
    static func request(choice: WorkspaceChoice, branch: String) -> WorkspaceRequest? {
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice {
        case .projectDefault: return nil
        case .root: return .root
        case .newWorktree: return .newWorktree(branch: branch.isEmpty ? nil : branch, baseRef: nil)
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

    static func canCreate(name: String, choice: WorkspaceChoice, branch: String, isCreating: Bool) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCreating
            && branchProblem(choice: choice, branch: branch) == nil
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

    /// The branch field's placeholder: the branch the daemon would use, else the generic one (also while the name is
    /// empty: the branch comes from the name).
    var branchPlaceholder: String {
        guard let query, !query.name.isEmpty, let preview, preview.kind == .worktree, let branch = preview.branch, !branch.isEmpty else { return Self.branchFallback }
        return branch
    }
}
