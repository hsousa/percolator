import Foundation
import PercolatorProtocol

/// What a worktree holds that its removal would lose.
enum WorktreeState: Equatable {
    case unmerged, dirty
    /// Nothing to lose. `verifiedTip`: the owned branch's tip found merged (nil without a branch to check), so its
    /// delete acts on exactly that commit (`WorktreeService.deleteBranch(verifiedTip:)`, #656).
    case clean(verifiedTip: String?)
}

/// Checks and removal of a session's owned worktree, shared by `archiveSession` and `removeProject`.
extension SessionManager {
    /// What a new worktree starts from when the request names nothing: `worktrees.baseRef`, else the default branch
    /// (`WorktreeService.defaultBase`), else the main checkout's `HEAD`. From the refs as they are.
    func newWorktreeBase(config: ResolvedConfig, repository: URL) async -> String {
        if let configured = config.configuredBaseRef { return configured }
        return await worktrees.defaultBase(repository: repository) ?? config.baseRef
    }

    /// The base a new worktree records (#1282): `ref`, unless it reads relative to `HEAD`, which inside the worktree
    /// would follow its own tip (Session = Uncommitted). `HEAD` itself: the main checkout's branch, or its commit when
    /// detached; `HEAD~1` and the like: their commit. `ref` as given when it doesn't resolve (the create fails then).
    func recordedBase(_ ref: String, repository: URL) async -> String {
        guard WorktreeService.isHeadRelative(ref),
              let commit = try? await worktrees.resolveCommit(ref, repository: repository) else { return ref }
        guard ref == "HEAD" || ref == "@" else { return commit }
        let branch = (try? await worktrees.currentBranch(worktree: repository)) ?? nil
        return branch ?? commit
    }

    /// Rows made before #1282 store a base relative to `HEAD` (the default `HEAD`) literally. Each becomes the branch
    /// sharing the most history with its worktree of the project's default branch (`WorktreeService.defaultBranch`) and
    /// the main checkout's branch (made while that was a feature, or a `develop` default); the default on a tie or
    /// when the worktree can't be read. Kept without either. Once at startup before serving; each project's branches
    /// read once. A nil base (the person's branch) is not touched.
    public func recordSymbolicWorktreeBases() async {
        var branchesByProject: [ProjectID: [String]] = [:]
        for session in await store.snapshot.sessions {
            guard case let .worktree(path, _, stored?, _) = session.workspace, WorktreeService.isHeadRelative(stored),
                  let project = await store.project(session.projectID) else { continue }
            let candidates: [String]
            if let known = branchesByProject[project.id] {
                candidates = known
            } else {
                let repository = URL(fileURLWithPath: project.path, isDirectory: true)
                let current = (try? await worktrees.currentBranch(worktree: repository)) ?? nil
                var found: [String] = []
                for branch in [await worktrees.defaultBranch(repository: repository), current].compactMap(\.self) where !found.contains(branch) {
                    found.append(branch)
                }
                branchesByProject[project.id] = found
                candidates = found
            }
            guard let base = await nearestBase(candidates, worktree: URL(fileURLWithPath: path, isDirectory: true)) else { continue }
            // Throws only for a session removed since the snapshot: nothing left to record.
            _ = try? await store.updateSession(session.id) { session in
                guard case let .worktree(path, branch, stored?, owned) = session.workspace, WorktreeService.isHeadRelative(stored) else { return }
                session.workspace = .worktree(path: path, branch: branch, baseRef: base, owned: owned)
            }
        }
    }

    /// Of `candidates`, the one `worktree`'s `HEAD` has the fewest commits beyond; the first on a tie or when none can be
    /// read.
    private func nearestBase(_ candidates: [String], worktree: URL) async -> String? {
        var best: (ref: String, ahead: Int)?
        for candidate in candidates {
            guard let ahead = await worktrees.commitsAhead(of: candidate, in: worktree) else { continue }
            if ahead < best?.ahead ?? .max { best = (candidate, ahead) }
        }
        return best?.ref ?? candidates.first
    }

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
