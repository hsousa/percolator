import Foundation

/// What a worktree holds that its removal would lose.
enum WorktreeState: Equatable {
    case unmerged, dirty
    /// Nothing to lose. `verifiedTip`: the owned branch's tip found merged (nil without a branch to check), so its
    /// delete acts on exactly that commit (`WorktreeService.deleteBranch(verifiedTip:)`, #656).
    case clean(verifiedTip: String?)
}

/// Checks and removal of a session's owned worktree, shared by `archiveSession` and `removeProject`.
extension SessionManager {
    /// The branch Percolator made for an owned worktree and that still exists: nil when the branch isn't ours (`baseRef`
    /// nil: an existing branch's, or one the worktree switched to), the worktree has no branch (detached HEAD), or it was
    /// deleted outside Percolator (nothing to check as merged, nothing to delete).
    func ownedBranch(repository: URL, branch: String?, baseRef: String?) async throws -> String? {
        guard baseRef != nil, let branch else { return nil }
        return try await worktrees.branchExists(repository: repository, branch: branch) ? branch : nil
    }

    /// Read-only: `.unmerged` when `branch` (an owned, existing one, made from `baseRef`) has commits not merged
    /// (`WorktreeService.mergedTip`), `.dirty` when the worktree is on disk with uncommitted changes, else `.clean`.
    func worktreeState(repository: URL, worktree: URL, branch: String?, baseRef: String?) async throws -> WorktreeState {
        var verifiedTip: String?
        if let branch {
            guard let tip = try await worktrees.mergedTip(repository: repository, branch: branch, baseRef: baseRef ?? "HEAD") else {
                return .unmerged
            }
            verifiedTip = tip
        }
        if FileManager.default.fileExists(atPath: worktree.path), try await worktrees.hasUncommittedChanges(worktree) { return .dirty }
        return .clean(verifiedTip: verifiedTip)
    }

    /// Removes the worktree (when on disk), prunes, and deletes `branch` (an owned, existing one; `verifiedTip` as
    /// `worktreeState` found it).
    func deleteWorktree(repository: URL, worktree: URL, branch: String?, verifiedTip: String?, force: Bool) async throws {
        if FileManager.default.fileExists(atPath: worktree.path) {
            try await worktrees.remove(repository: repository, path: worktree, force: force)
        }
        try await worktrees.prune(repository: repository)
        if let branch {
            try await worktrees.deleteBranch(repository: repository, branch: branch, force: force, verifiedTip: verifiedTip)
        }
    }
}
