import Foundation
import os
import PercolatorProtocol

/// `disk.disposable` (#801, ADR 0017): after an archive or a slot prune, the project's rules are applied to every checkout
/// with a live session, its root included, once the project's cleanups (#606) queued before it are done.
extension SessionManager {
    func setTicketWorktrees(_ provider: (@Sendable () async -> [String]?)?) { ticketWorktrees = provider }

    /// Queues a sweep of `project` behind its queued cleanups and sweeps; one already queued and not started covers this
    /// request. Returns at once.
    func scheduleDisposableSweep(_ project: ProjectID) {
        guard pendingDisposableSweeps.insert(project).inserted else { return }
        let cleanups = worktreeCleanups[project]?.task
        let previous = disposableSweeps[project]
        disposableSweeps[project] = Task { [self] in
            await cleanups?.value
            await previous?.value
            await runDisposableSweep(project)
        }
    }

    /// Returns once no sweep of `project` is queued or running (including ones queued while waiting).
    func waitForDisposableSweeps(_ project: ProjectID) async {
        var waited: Task<Void, Never>?
        while let task = disposableSweeps[project], task != waited {
            await task.value
            waited = task
        }
    }

    /// The sweep itself (a queued one, or a test's direct call).
    func runDisposableSweep(_ id: ProjectID) async {
        pendingDisposableSweeps.remove(id)
        guard !removingProjects.contains(id), let project = await store.project(id), project.isGitRepository else { return }
        // Read now, not when queued: a rule removed meanwhile deletes nothing.
        let rules = await configs.config(for: project).disposable
        guard !rules.isEmpty else { return }
        let snapshot = await store.snapshot
        let live = snapshot.sessions.filter { $0.status != .archived }
        var checkouts: [URL] = [URL(fileURLWithPath: project.path, isDirectory: true)]
        for session in live where session.projectID == id && session.status != .creating {
            checkouts.append(session.workspace(in: project))
        }
        // Every other place a checkout lives (one being created included): a match holding one is never deleted.
        var protected = snapshot.projects.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        for session in live {
            if let owner = snapshot.projects.first(where: { $0.id == session.projectID }) { protected.append(session.workspace(in: owner)) }
        }
        // Unknown registered worktrees would leave someone's checkout unprotected: no list, no sweep (as an unreadable store).
        guard let registered = try? await worktrees.list(repository: URL(fileURLWithPath: project.path, isDirectory: true)) else {
            Self.logger.error("Skipped the disposable sweep of \(project.name, privacy: .public): git worktree list failed")
            return
        }
        protected += registered.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        protected += poolSlots(id).map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        let tickets: [String]
        if let ticketWorktrees {
            guard let read = await ticketWorktrees() else {
                Self.logger.error("Skipped the disposable sweep of \(project.name, privacy: .public): the xcslot store is unreadable")
                return
            }
            tickets = read
        } else {
            tickets = []
        }
        let resolved = await BlockingIO.runToCompletion { [checkouts, protected] in
            (
                checkouts: Self.uniqueExisting(checkouts),
                protected: protected.map(\.canonicalized.path),
                tickets: tickets.map { URL(fileURLWithPath: $0, isDirectory: true).canonicalized.path }
            )
        }
        for checkout in resolved.checkouts {
            let caseInsensitive = checkout.caseInsensitive
            // A build queued or running in this checkout may be writing what a rule matches.
            if resolved.tickets.contains(where: { Confinement.isInside($0, checkout.url.path, caseInsensitive: caseInsensitive) }) {
                continue
            }
            await disposableSweeper.sweep(checkout: checkout.url, rules: rules, protected: resolved.protected)
        }
    }

    /// Canonical, existing folders, first spelling of each kept.
    private nonisolated static func uniqueExisting(_ folders: [URL]) -> [(url: URL, caseInsensitive: Bool)] {
        var seen = Set<String>()
        var result: [(url: URL, caseInsensitive: Bool)] = []
        for folder in folders {
            let canonical = folder.canonicalized
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let caseInsensitive = canonical.isOnCaseInsensitiveVolume
            let key = caseInsensitive ? canonical.path.lowercased() : canonical.path
            guard seen.insert(key).inserted else { continue }
            result.append((canonical, caseInsensitive))
        }
        return result
    }
}
