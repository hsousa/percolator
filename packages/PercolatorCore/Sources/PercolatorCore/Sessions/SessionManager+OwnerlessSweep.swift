import Foundation
import PercolatorProtocol

/// Leftovers whose owner is gone (#802, ADR 0017): trash entries no cleanup owns, DerivedData of workspaces gone from
/// Percolator's worktree folders, simulators of gone worktrees; plus expired private simulators (#1019). Triggers: committed archive, each `pruneWorktreePools`
/// pass (startup, daily); the low-space monitor (#803) goes through `scheduleOwnerlessSweep` too. One queue, daemon-wide.
extension SessionManager {
    /// Queues a sweep after the running one; one already queued and not started covers this request. Returns at once.
    func scheduleOwnerlessSweep() {
        guard !ownerlessSweepPending else { return }
        ownerlessSweepPending = true
        let previous = ownerlessSweep
        // Behind every cleanup queued so far: an archive's own artifact clean goes first, not alongside.
        let cleanups = worktreeCleanups.values.map(\.task)
        ownerlessSweep = Task { [self] in
            for cleanup in cleanups { await cleanup.value }
            await previous?.value
            await runQueuedOwnerlessSweep()
        }
    }

    private func runQueuedOwnerlessSweep() async {
        ownerlessSweepPending = false
        await sweepOwnerless()
    }

    /// Returns once no ownerless sweep is queued or running (including ones queued while waiting).
    func waitForOwnerlessSweeps() async {
        var waited: Task<Void, Never>?
        while let task = ownerlessSweep, task != waited {
            await task.value
            waited = task
        }
    }

    /// The sweep itself (a queued one or a test's direct call; anything else schedules).
    func sweepOwnerless() async {
        // Claimed before the first await: a cleanup trashing meanwhile claims its own.
        let remnants = claimUnownedTrash()
        let roots = await ownerlessRoots()
        async let trash: Void = deleteTrashEntries(remnants)
        if let cleaner {
            await cleaner.sweepOwnerless(roots: roots)
            // And every checkout's private simulators nobody touched for xcslot's retention (`sim expire`, 14 days; #1019, #1060).
            await cleaner.deleteExpiredSimulators(nil)
        }
        await trash
    }

    /// Percolator's worktree folders, where a gone checkout's DerivedData is Percolator's: its worktrees root, trash, merge queue and setup test folders, each
    /// git project's configured worktree folder, and the folder holding every worktree a session owns (archived ones too:
    /// an earlier `worktrees.directory`). Never a project folder itself: a live checkout owns what's in it.
    func ownerlessRoots() async -> [String] {
        var roots = [paths.worktreesRoot.path, paths.worktreeTrashRoot.path, paths.mergeQueueRoot.path, paths.setupTestsRoot.path]
        let projects = await store.projects
        for project in projects where project.isGitRepository {
            // A refused `worktrees.directory` never held a worktree: nothing of the project's lives there.
            if let folder = try? await worktreeRoot(for: project, config: configs.config(for: project)) { roots.append(folder.path) }
        }
        let projectPaths = Set(projects.map(\.path))
        for session in await store.snapshot.sessions {
            // Owned only: an adopted worktree's parent (`~/Code`) holds other tools' checkouts.
            guard case let .worktree(path, _, _, true) = session.workspace else { continue }
            let parent = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent().path
            // A worktree right in a project folder: that folder is a live checkout, never a root.
            if !projectPaths.contains(parent) { roots.append(parent) }
        }
        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }
}
