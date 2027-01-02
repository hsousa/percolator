import Foundation
import os
import PercolatorProtocol

/// `disk.disposable` (#801, ADR 0017): after an archive or a slot prune, the project's rules are applied to every checkout
/// with a live session, its root included, once the project's cleanups (#606) queued before it are done.
extension SessionManager {
    func setTicketWorktrees(_ provider: (@Sendable () async -> [TicketPlace]?)?) { ticketWorktrees = provider }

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
        guard let context = await disposableContext(project) else { return }
        for checkout in context.checkouts {
            await disposableSweeper.sweep(checkout: checkout, rules: context.rules, protected: context.protected, needs: context.needs)
        }
    }

    /// `disk.skipped` (#1734): what the rules match in the project's checkouts, a build in them or not, and the project needs.
    func diskSkipped(_ params: DiskSkippedParams) async throws -> DiskSkipped {
        guard let project = await store.project(params.projectID), !removingProjects.contains(project.id) else {
            throw Self.noSuchProject(params.projectID)
        }
        guard project.isGitRepository else { return DiskSkipped(paths: []) }
        guard let context = await disposableContext(project) else { return DiskSkipped(paths: nil) }
        var needed = Set<String>()
        for checkout in context.everyCheckout {
            let plan = await disposableSweeper.plan(
                checkout: checkout, rules: context.rules, protected: context.protected, needs: context.needs)
            guard !plan.gitFailed else { return DiskSkipped(paths: nil) }
            needed.formUnion(plan.needed)
        }
        return DiskSkipped(paths: needed.sorted())
    }

    func setVMResultsKeepSetting(_ setting: (@Sendable () async -> String?)?) { vmResultsKeepSetting = setting }

    /// What cleaning up a git project needs, read now: the rules that apply (the built-in ones and the config's) and what the
    /// project needs (#1734), both from one read of its config; from one snapshot, the checkouts they apply to (root + every
    /// live, non-creating session's workspace + the merge queue's worktree; canonical, existing, deduped) minus any an xcslot ticket's worktree lies in
    /// (a build queued or running there may be writing what a rule matches), every checkout path a match must never hold
    /// (canonical) and the tickets' worktrees (canonical). Nil when one of them can't be known (a config file or the xcslot store
    /// is unreadable, `git worktree list` failed): nothing may be deleted then.
    func disposableContext(_ project: Project) async -> DisposableContext? {
        let read = await configs.layers(for: project)
        // A file that can't be read may be the one naming what the project needs.
        guard !read.layers.unreadable else {
            Self.logger.error("Skipped disposable paths of \(project.name, privacy: .public): its config can't be read")
            return nil
        }
        let declared = read.config.disposable
        let rules = DisposableRule.effective(declared, vmResultsKeep: await vmResultsKeepSetting?())
        let needs = NeededPaths(read.config.worktreeSetup)
        let snapshot = await store.snapshot
        let live = snapshot.sessions.filter { $0.status != .archived }
        // Every other place a checkout lives (one being created included): a match holding one is never deleted.
        var protected = snapshot.projects.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        for session in live {
            if let owner = snapshot.projects.first(where: { $0.id == session.projectID }) { protected.append(session.workspace(in: owner)) }
        }
        let queue = await mergeQueue?.checkout(project.id).map { [URL(fileURLWithPath: $0.path, isDirectory: true)] } ?? []
        let checkouts = [URL(fileURLWithPath: project.path, isDirectory: true)]
            + Self.workingSessions(of: project.id, in: snapshot.sessions).map { $0.workspace(in: project) }
            + queue
        // Unknown registered worktrees would leave someone's checkout unprotected: no list, no sweep (as an unreadable store).
        guard let registered = try? await worktrees.list(repository: URL(fileURLWithPath: project.path, isDirectory: true)) else {
            Self.logger.error("Skipped disposable paths of \(project.name, privacy: .public): git worktree list failed")
            return nil
        }
        protected += registered.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        protected += poolSlots(project.id).map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        let tickets: [TicketPlace]
        if let ticketWorktrees {
            guard let read = await ticketWorktrees() else {
                Self.logger.error("Skipped disposable paths of \(project.name, privacy: .public): the xcslot store is unreadable")
                return nil
            }
            tickets = read
        } else {
            tickets = []
        }
        return await BlockingIO.runToCompletion { [protected] in
            let canonical = tickets.map { TicketPlace(worktree: URL(fileURLWithPath: $0.worktree, isDirectory: true).canonicalized.path, running: $0.running) }
            let paths = canonical.map(\.worktree)
            let every = Self.uniqueExisting(checkouts)
            let unticketed = every.filter { checkout in
                !paths.contains { Confinement.isInside($0, checkout.url.path, caseInsensitive: checkout.caseInsensitive) }
            }
            return DisposableContext(
                rules: rules, declaresRules: !declared.isEmpty, needs: needs, checkouts: unticketed.map(\.url), everyCheckout: every.map(\.url),
                protected: protected.map(\.canonicalized.path), tickets: canonical)
        }
    }

    /// The project's sessions that work in a checkout: neither archived nor still being created.
    nonisolated static func workingSessions(of project: ProjectID, in sessions: [Session]) -> [Session] {
        sessions.filter { $0.projectID == project && $0.status != .archived && $0.status != .creating }
    }

    /// Canonical, existing folders, first spelling of each kept.
    nonisolated static func uniqueExisting(_ folders: [URL]) -> [(url: URL, caseInsensitive: Bool)] {
        var seen = Set<String>()
        return folders.compactMap { folder in
            guard let checkout = existingFolder(folder), seen.insert(checkout.key).inserted else { return nil }
            return (checkout.url, checkout.caseInsensitive)
        }
    }

    /// `folder` canonicalized when it is an existing folder, with the key two spellings of it share (lowercased on a
    /// case-insensitive volume). Blocking.
    nonisolated static func existingFolder(_ folder: URL) -> (url: URL, caseInsensitive: Bool, key: String)? {
        let canonical = folder.canonicalized
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let caseInsensitive = canonical.isOnCaseInsensitiveVolume
        return (canonical, caseInsensitive, caseInsensitive ? canonical.path.lowercased() : canonical.path)
    }
}

/// `SessionManager.disposableContext`'s answer.
struct DisposableContext: Sendable {
    var rules: [DisposableRule]
    /// The config has a rule of its own (the rest are built in).
    var declaresRules: Bool
    var needs: NeededPaths
    /// Where the rules apply now (unticketed).
    var checkouts: [URL]
    /// Those a build holds now included.
    var everyCheckout: [URL]
    var protected: [String]
    /// Canonical worktrees.
    var tickets: [TicketPlace]

    /// A ticket's worktree (queued or running; only running ones when `runningOnly`) lies at or inside `checkout`.
    func isTicketed(_ checkout: String, caseInsensitive: Bool, runningOnly: Bool = false) -> Bool {
        tickets.contains { (!runningOnly || $0.running) && Confinement.isInside($0.worktree, checkout, caseInsensitive: caseInsensitive) }
    }
}
