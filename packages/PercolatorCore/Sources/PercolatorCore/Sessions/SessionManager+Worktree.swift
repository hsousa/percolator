import Foundation

/// What a worktree holds that its removal would lose.
enum WorktreeState: Equatable {
    case unmerged, dirty, clean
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

    /// Read-only: `.unmerged` when `branch` (an owned, existing one) has commits not merged, `.dirty` when the worktree
    /// is on disk with uncommitted changes, else `.clean`.
    func worktreeState(repository: URL, worktree: URL, branch: String?) async throws -> WorktreeState {
        if let branch, try await worktrees.isBranchMerged(repository: repository, branch: branch) == false { return .unmerged }
        if FileManager.default.fileExists(atPath: worktree.path), try await worktrees.hasUncommittedChanges(worktree) { return .dirty }
        return .clean
    }

    /// Removes the worktree (when on disk), prunes, and deletes `branch` (an owned, existing one).
    func deleteWorktree(repository: URL, worktree: URL, branch: String?, force: Bool) async throws {
        if FileManager.default.fileExists(atPath: worktree.path) {
            try await worktrees.remove(repository: repository, path: worktree, force: force)
        }
        try await worktrees.prune(repository: repository)
        if let branch { try await worktrees.deleteBranch(repository: repository, branch: branch, force: force) }
    }
}
