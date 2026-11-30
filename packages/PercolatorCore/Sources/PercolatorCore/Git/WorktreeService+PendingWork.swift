import Foundation

/// What a checkout still holds for the person to finish (#1120): files with uncommitted changes and commits that landed
/// nowhere. Read-only git only.
struct PendingWork: Equatable, Sendable {
    var uncommittedFiles: Int
    var unlandedCommits: Int

    var isEmpty: Bool { uncommittedFiles == 0 && unlandedCommits == 0 }
}

extension WorktreeService {
    /// `workspace`'s pending work. A worktree (`baseRef` given) counts its `HEAD`'s commits on neither `baseRef`, the main
    /// checkout's `HEAD` nor any remote-tracking ref, read in `repository`; a project root (`baseRef` nil)
    /// counts commits on no remote, and none when the repository has no remote (a local-only repository would always
    /// have some). An unresolvable `baseRef` counts against the remotes alone, or not at all without any. Throws for a
    /// folder git can't read (the caller then skips the check).
    func pendingWork(workspace: URL, repository: URL, baseRef: String?) async throws -> PendingWork {
        // Every untracked file, whatever `status.showUntrackedFiles` says: a new folder is as many files as it holds.
        let status = try await read(["status", "--porcelain", "--untracked-files=all"], in: workspace)
        let uncommitted = status.split(separator: "\n", omittingEmptySubsequences: true).count
        let hasRemote = !(try await read(["for-each-ref", "--count=1", "refs/remotes"], in: repository))
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var exclusions = hasRemote ? ["--remotes"] : []
        if let baseRef {
            // Landed also = in the main checkout's `HEAD`, as archive's merge check sees it (a commit `baseRef`: forks).
            // `baseRef` comes from config or storage: never let it read as an option.
            for ref in ["HEAD", baseRef] where !ref.hasPrefix("-") {
                if let commit = try? await resolveCommit(ref, repository: repository), !exclusions.contains(commit) { exclusions.append(commit) }
            }
        }
        // An unborn branch has no commits to land.
        guard let tip = try? await resolveCommit("HEAD", repository: workspace), !exclusions.isEmpty else {
            return PendingWork(uncommittedFiles: uncommitted, unlandedCommits: 0)
        }
        let count = try await read(["rev-list", "--count", tip, "--not"] + exclusions, in: repository)
        return PendingWork(uncommittedFiles: uncommitted, unlandedCommits: Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }
}
