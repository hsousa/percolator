import Foundation

/// The main checkout's one move (ADR 0063, #1605): forward to a commit of the target branch, or not at all. Never a merge
/// commit, rebase, stash, reset or branch switch.
extension WorktreeService {
    /// What keeps the folder where it is.
    enum FolderObstacle: Sendable, Equatable {
        /// nil: on no branch.
        case otherBranch(String?)
        case ownCommits
        case uncommitted
        /// nil: another git command holds the index.
        case operation(String?)
        case fileInTheWay(String)
        /// `index.lock` of a command that ended without removing it (a crash, a power cut).
        case staleLock(String)
    }

    /// A lock this old belongs to no command that still runs: none of ours may take longer.
    private static let staleLockAge: TimeInterval = 15 * 60

    /// Commits of `commit` that `folder`'s `HEAD` doesn't have.
    func commitsBehind(_ commit: String, in folder: URL) async throws -> Int {
        let output = try await read(["rev-list", "--count", "HEAD..\(commit)", "--"], in: folder)
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    func obstacle(to commit: String, of branch: String, in folder: URL) async throws -> FolderObstacle? {
        // First: a rebase or bisect leaves the branch, which says less.
        if let operation = try await operation(in: folder) { return operation }
        let current = try await currentBranch(worktree: folder)
        guard current == branch else { return .otherBranch(current) }
        let head = try await headCommit(of: folder)
        guard try await isAncestor(head, of: commit, repository: folder) else { return .ownCommits }
        // An untracked file stays where it is, unless the update brings one there.
        // A submodule isn't moved along (as `git pull`), so it is off after any landing that changes it: no work of anyone's.
        guard try await read(["status", "--porcelain", "--untracked-files=no", "--ignore-submodules=all"], in: folder).isEmpty else { return .uncommitted }
        return try await fileInTheWay(of: commit, from: head, in: folder).map(FolderObstacle.fileInTheWay)
    }

    private func operation(in folder: URL) async throws -> FolderObstacle? {
        let path = try await read(["rev-parse", "--absolute-git-dir"], in: folder).trimmingCharacters(in: .newlines)
        let lock = "\(path)/index.lock"
        let marks = [
            ("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"),
            ("REVERT_HEAD", "revert"), ("sequencer", "cherry-pick"), ("BISECT_LOG", "bisect"),
        ]
        return await BlockingIO.runToCompletion {
            if let mark = marks.first(where: { FileManager.default.fileExists(atPath: "\(path)/\($0.0)") }) { return .operation(mark.1) }
            guard let made = (try? FileManager.default.attributesOfItem(atPath: lock))?[.modificationDate] as? Date else { return nil }
            return Date().timeIntervalSince(made) > Self.staleLockAge ? .staleLock(lock) : .operation(nil)
        }
    }

    /// `git merge --ff-only`, whatever the repository's merge options say. git looks again itself and refuses, changing
    /// nothing, when a file changed or appeared where it would write, or `HEAD` has other commits. It moves whatever branch
    /// `HEAD` is on: call it right after `obstacle`. Without hooks: `post-merge` runs on
    /// its own, under a time limit (`MergeQueue.runPostMerge`).
    func fastForward(_ folder: URL, to commit: String, environment: [String: String]) async throws {
        try await git.run(
            [
                "-c", "core.hooksPath=/dev/null", "merge", "--ff-only", "--no-squash", "--no-autostash", "--no-overwrite-ignore", "--no-stat",
                "--quiet", commit,
            ],
            in: folder, timeout: Self.queueCheckoutTimeout, environment: environment.merging(["GIT_REFLOG_ACTION": "merge queue"]) { $1 })
    }
}
