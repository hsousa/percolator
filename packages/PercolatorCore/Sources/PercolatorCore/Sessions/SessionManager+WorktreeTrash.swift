import Foundation
import PercolatorProtocol
import os

/// What's left to do once a worktree is out of its place (#606): run in the background, after the archive or project
/// removal answered.
struct WorktreeCleanup: Sendable {
    var repository: URL
    /// The worktree's folder in the trash; nil when it was already gone (nothing to delete, no artifacts to clean).
    var trashed: URL?
    /// The worktree's canonical original path: its DerivedData and simulators are keyed by it.
    var originalPath: String
    /// An owned, existing branch to delete (`ownedBranch`); nil keeps every branch.
    var branch: String?
    /// The branch tip the archive or removal found merged: the non-forced delete acts on exactly it (#656).
    var verifiedTip: String?
    var force: Bool
    /// Opens the warning when a step fails ("Archived fix-sync").
    var subject: String
    /// Whose conversation gets the warning; nil logs it only (a removed project has no session left to show it).
    var agentID: AgentID?
}

/// Background worktree cleanup (#606): prune, branch delete, trash deletion, artifacts. One chain per project, so a
/// project removal never races an archive's branch delete. A failure never un-archives: it leaves a warning.
extension SessionManager {
    func setWorktreeTrashForTesting(_ trash: WorktreeTrash) { worktreeTrash = trash }
    func setBeforeWorktreeCleanupWaitForTesting(_ hook: (@Sendable () async -> Void)?) { beforeWorktreeCleanupWait = hook }

    /// Moves `folder` into the trash and claims the entry (`ownedTrash`) for the cleanup that will delete it, so an
    /// ownerless sweep (#802) never takes it first.
    func trashOwned(_ folder: URL, label: String) throws -> URL {
        let trashed = try worktreeTrash.trash(folder, label: label)
        ownedTrash.insert(trashed.lastPathComponent)
        return trashed
    }

    /// Moves `worktree` into the trash; nil (folder untouched) when it can't be a rename, so the caller removes it with git.
    /// A locked worktree (or one git can't list) is never trashed: `git worktree remove` refuses it as before #606, where a
    /// rename would delete it anyway.
    func trashWorktree(_ worktree: URL, of session: SessionID, repository: URL) async -> URL? {
        let target = worktree.canonicalized.path
        guard let listed = try? await worktrees.list(repository: repository),
              !listed.contains(where: { $0.isLocked && URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path == target })
        else { return nil }
        do {
            return try trashOwned(worktree, label: session.local)
        } catch {
            Self.logger.notice("Couldn't move \(worktree.path, privacy: .public) to the trash, removing it in place: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Archive's removal of its owned worktree, past every refusal and with the work stopped: trashed, or already gone,
    /// returns the cleanup to queue whatever the commit does. Not trashable (locked, another volume, permissions): removed
    /// in place before the reply as before #606 (nil), its artifacts cleaned once gone even if prune or the branch delete throws.
    func takeArchivedWorktree(
        of session: Session, repository: URL, worktree: URL, branch: String?, verifiedTip: String?, force: Bool
    ) async throws -> WorktreeCleanup? {
        let original = worktree.canonicalized.path
        func cleanup(trashed: URL?) -> WorktreeCleanup {
            // An archive's cleanup: its warning goes to the session's default agent.
            WorktreeCleanup(
                repository: repository, trashed: trashed, originalPath: original, branch: branch, verifiedTip: verifiedTip, force: force,
                subject: "Archived \(session.name)", agentID: session.defaultAgent?.id
            )
        }
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            // Removed outside Percolator: only git's record and the branch are left.
            return cleanup(trashed: nil)
        }
        if let trashed = await trashWorktree(worktree, of: session.id, repository: repository) {
            return cleanup(trashed: trashed)
        }
        try await worktrees.remove(repository: repository, path: worktree, force: force)
        defer { cleanArtifacts(ofRemovedWorktree: original) }
        try await deleteWorktree(repository: repository, worktree: worktree, branch: branch, verifiedTip: verifiedTip, force: force)
        return nil
    }

    /// Queues `cleanup` after the project's earlier ones; returns at once.
    func scheduleWorktreeCleanup(_ cleanup: WorktreeCleanup, in project: ProjectID) {
        nextCleanupToken += 1
        let token = nextCleanupToken
        let previous = worktreeCleanups[project]?.task
        let task = Task { [self] in
            await previous?.value
            await runWorktreeCleanup(cleanup)
            finishWorktreeCleanup(project, token: token)
        }
        worktreeCleanups[project] = (token, task)
    }

    private func finishWorktreeCleanup(_ project: ProjectID, token: UInt64) {
        if worktreeCleanups[project]?.token == token { worktreeCleanups[project] = nil }
    }

    /// Returns once no cleanup of `project` is queued or running (including ones queued while waiting).
    func waitForWorktreeCleanups(_ project: ProjectID) async {
        while let task = worktreeCleanups[project]?.task { await task.value }
    }

    private func runWorktreeCleanup(_ cleanup: WorktreeCleanup) async {
        var left: [String] = []
        // Git sees the folder gone and forgets the worktree; only then can the branch it held be deleted.
        do {
            try await worktrees.prune(repository: cleanup.repository)
        } catch {
            left.append("git still lists the worktree (\(String(describing: error)))")
        }
        if let branch = cleanup.branch {
            do {
                try await worktrees.deleteBranch(
                    repository: cleanup.repository, branch: branch, force: cleanup.force, verifiedTip: cleanup.verifiedTip
                )
            } catch {
                left.append("branch \(branch) was kept")
            }
        }
        if let trashed = cleanup.trashed {
            do {
                try await worktreeTrash.delete(trashed)
            } catch {
                left.append("its folder was left in \(trashed.path)")
            }
            // Tried: what's left is a remnant for the next ownerless sweep.
            ownedTrash.remove(trashed.lastPathComponent)
            cleanArtifacts(ofRemovedWorktree: cleanup.originalPath)
        }
        guard !left.isEmpty else { return }
        let text = "\(cleanup.subject), but its worktree cleanup didn't finish: \(left.joined(separator: "; "))."
        Self.logger.error("\(text, privacy: .public)")
        if let agentID = cleanup.agentID {
            agents.hub.publish(.notice(AgentNotice(level: .warning, text: text, sentAt: now())), for: agentID)
        }
    }

    /// At daemon start, before serving: takes the trash's contents (a previous daemon's unfinished deletions) and deletes
    /// them in the background, after pruning every git project. Entries trashed later belong to their own cleanup.
    func startWorktreeTrashSweep() async {
        await trashLeftSetupTests()
        let leftovers = claimUnownedTrash()
        guard !leftovers.isEmpty else { return }
        Task { await sweep(leftovers) }
    }

    /// The sweep, awaited (tests).
    func sweepWorktreeTrash() async {
        await sweep(claimUnownedTrash())
    }

    private func sweep(_ leftovers: [URL]) async {
        guard !leftovers.isEmpty else { return }
        for project in await store.projects where project.isGitRepository {
            do {
                try await worktrees.prune(repository: URL(fileURLWithPath: project.path, isDirectory: true))
            } catch {
                Self.logger.error("Couldn't prune the worktrees of \(project.name, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        await deleteTrashEntries(leftovers)
    }

    /// Trash entries no cleanup or sweep owns, claimed for the caller (synchronous: nobody claims them in between).
    func claimUnownedTrash() -> [URL] {
        let unowned = worktreeTrash.leftovers().filter { !ownedTrash.contains($0.lastPathComponent) }
        ownedTrash.formUnion(unowned.map(\.lastPathComponent))
        return unowned
    }

    /// Deletes claimed trash entries one by one, releasing each claim once tried; failures are logged.
    func deleteTrashEntries(_ entries: [URL]) async {
        for folder in entries {
            do {
                try await worktreeTrash.delete(folder)
            } catch {
                Self.logger.error("Couldn't delete \(folder.path, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            ownedTrash.remove(folder.lastPathComponent)
        }
    }
}
