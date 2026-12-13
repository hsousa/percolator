import Foundation
import PercolatorProtocol

/// Session-scoped `disk.usage` / `disk.reclaim` (#810, ADR 0018): what an agent may see and prune of its own session's
/// checkout. Usage is scanned now and never cached (the person's project answer stays theirs); a prune applies the
/// built-in and declared `disk.disposable` rules to that one checkout under the daemon sweep's guarantees, queued like one.
/// Only a running build in the checkout blocks it: a queued one hasn't started writing.
extension SessionManager {
    func sessionDiskUsage(session id: SessionID, in project: Project) async throws -> DiskUsage {
        let (checkout, all) = try await sessionCheckout(id, in: project)
        let declared = project.isGitRepository ? await configs.config(for: project).disposable : []
        // Every checkout's path: artifacts go to the deepest one, so a nested worktree keeps its own DerivedData.
        let own = await cleaner?.artifacts(of: all.map(\.path))[checkout.path] ?? CheckoutArtifacts()
        // Expired private simulators are disposable with or without rules, where a prune can run at all (git).
        let expired = project.isGitRepository ? own.expiredSimulators.map(\.directory.path) : []
        var root = checkout.url
        // Nil = nothing declared, expired nor matched by a built-in rule, or what is in use can't be told (git or xcslot
        // unreadable): never "nothing to delete".
        var disposable: [String]?
        var vmResultsNotIgnored = false
        if project.isGitRepository, let context = await disposableContext(project, rules: await effectiveRules(declared)) {
            let plan = await disposableSweeper.plan(checkout: checkout.url, rules: context.rules, protected: context.protected)
            root = plan.root
            vmResultsNotIgnored = plan.vmResultsNotIgnored
            if !declared.isEmpty || !expired.isEmpty || !plan.targets.isEmpty {
                disposable = DisposableSweeper.outermost(plan.targets, caseInsensitive: checkout.caseInsensitive)
            }
        }
        let sizes = await BlockingIO.runToCompletion { [root, disposable] in
            (
                worktree: DiskSizer.allocatedBytes(of: checkout.path, skipNestedCheckouts: true),
                derivedData: own.derivedData.map { DiskSizer.allocatedBytes(of: $0.path) }.reduce(0, +),
                simulators: own.simulators.map { DiskSizer.allocatedBytes(of: $0.directory.path) }.reduce(0, +),
                disposable: disposable == nil ? 0 : ((disposable ?? []).map { root.path + "/" + $0 } + expired)
                    .map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +)
            )
        }
        let terminalMemory = await terminals.mirrorMemory(of: [id])
        // Only the caller's own id: a tool connection sees no other session (`ToolScope.filter`).
        let usage = DiskCheckoutUsage(
            path: checkout.path, sessionIDs: [id], slot: checkout.slot, worktreeBytes: sizes.worktree,
            derivedDataBytes: sizes.derivedData, simulatorBytes: sizes.simulators, disposableBytes: sizes.disposable,
            disposablePaths: disposable.map { Array(($0 + expired).prefix(DiskReclaimEntry.maxPaths)) },
            vmResultsNotIgnored: vmResultsNotIgnored ? true : nil, terminalMemoryBytes: terminalMemory > 0 ? terminalMemory : nil
        )
        return DiskUsage(projectID: project.id, scannedAt: now(), volumes: await diskVolumes(of: [checkout.url]), checkouts: [usage])
    }

    func sessionDiskReclaim(_ params: DiskReclaimParams, session id: SessionID, in project: Project) async throws -> DiskReclaimResult {
        guard let items = params.items, !items.isEmpty, items.allSatisfy({ $0.kind == .automatic }) else {
            throw ProtocolError(code: .invalidRequest, message: "A session's prune deletes disposable paths only")
        }
        _ = try await workingSession(id, in: project)
        let entry: DiskReclaimEntry
        if params.dryRun {
            entry = try await pruneSession(id, in: project, dryRun: true).get()
        } else {
            // Queued like a daemon sweep: never two deleters over the same matches.
            entry = try await serializedWithDisposableSweeps(project.id) { await self.pruneSession(id, in: project, dryRun: false) }.get()
            if entry.outcome == .removed { dropDiskUsage(project.id) }
        }
        let freed = entry.outcome == .removed ? entry.bytes : 0
        return DiskReclaimResult(projectID: project.id, dryRun: params.dryRun, entries: [entry], freedBytes: freed)
    }

    /// The session's checkout (as `diskCheckouts` sees it) and every checkout of the project.
    /// The session, when it is the project's and works in a checkout (neither archived nor being created).
    private func workingSession(_ id: SessionID, in project: Project) async throws(ProtocolError) -> Session {
        guard let session = await store.session(id), session.projectID == project.id else {
            throw ProtocolError(code: .notFound, message: "No such session \(id) in \(project.name)")
        }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        guard session.status != .creating else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is still being created") }
        return session
    }

    private func sessionCheckout(_ id: SessionID, in project: Project) async throws(ProtocolError) -> (checkout: DiskCheckout, all: [DiskCheckout]) {
        let session = try await workingSession(id, in: project)
        let all = await diskCheckouts(project)
        guard let checkout = all.first(where: { $0.sessionIDs.contains(id) }) else {
            throw ProtocolError(code: .worktreeMissing, message: "\(session.name)'s checkout is missing")
        }
        return (checkout, all)
    }

    private static let buildRunning = "A build is running in it: prune once it ends"

    /// One prune (or its dry run) of the session's checkout, everything re-read now. Errors as a value: it runs in the
    /// sweep queue.
    private func pruneSession(_ id: SessionID, in project: Project, dryRun: Bool) async -> Result<DiskReclaimEntry, ProtocolError> {
        let item = DiskReclaimItem(kind: .automatic)
        func skipped(_ reason: String) -> Result<DiskReclaimEntry, ProtocolError> {
            .success(DiskReclaimEntry(item: item, bytes: 0, outcome: .skipped, reason: reason))
        }
        guard !removingProjects.contains(project.id) else { return .failure(Self.noSuchProject(project.id)) }
        let checkout: DiskCheckout
        let all: [DiskCheckout]
        do {
            (checkout, all) = try await sessionCheckout(id, in: project)
        } catch {
            return .failure(error)
        }
        let rules = await disposableRules(project)
        let expired = await expiredSimulators(of: all)[checkout.path] ?? []
        guard let context = await disposableContext(project, rules: rules) else {
            return skipped("Couldn't tell what is in use (git or xcslot unreadable)")
        }
        guard !context.isTicketed(checkout.path, caseInsensitive: checkout.caseInsensitive, runningOnly: true) else {
            return skipped(Self.buildRunning)
        }
        // The caller is busy (it is calling); another session sharing the checkout may be writing its output.
        let others = Set(checkout.sessionIDs).subtracting([id])
        guard !(await store.snapshot.sessions).contains(where: { others.contains($0.id) && Self.isBusy($0) }) else {
            return skipped("Another session working in this checkout is busy: prune once it settles")
        }
        let plan = await disposableSweeper.plan(checkout: checkout.url, rules: rules, protected: context.protected)
        let caseInsensitive = checkout.caseInsensitive
        if dryRun {
            let outer = DisposableSweeper.outermost(plan.targets, caseInsensitive: caseInsensitive)
            let devices = expired.map(\.directory.path)
            guard !outer.isEmpty || !devices.isEmpty else { return skipped("Nothing to delete now") }
            let bytes = await BlockingIO.runToCompletion {
                (outer.map { plan.root.path + "/" + $0 } + devices).map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +)
            }
            return .success(DiskReclaimEntry(
                item: item, bytes: bytes, outcome: .candidate, paths: Array((outer + devices).prefix(DiskReclaimEntry.maxPaths))))
        }
        // Planning awaited git: a queued build may have started since. Read again right before deleting.
        if let ticketWorktrees {
            guard let tickets = await ticketWorktrees() else { return skipped("Couldn't tell what is in use (git or xcslot unreadable)") }
            let checkoutPath = checkout.path
            let running = await BlockingIO.runToCompletion {
                tickets.contains {
                    $0.running && Confinement.isInside(
                        URL(fileURLWithPath: $0.worktree, isDirectory: true).canonicalized.path, checkoutPath, caseInsensitive: caseInsensitive)
                }
            }
            guard !running else { return skipped(Self.buildRunning) }
        }
        guard !removingProjects.contains(project.id) else { return .failure(Self.noSuchProject(project.id)) }
        let result = await BlockingIO.runToCompletion { ReclaimDeletion.matches(plan.targets, in: plan.root) }
        let devices = await deleteExpiredSimulators(expired)
        guard result.removedAny || !devices.paths.isEmpty else { return skipped("Nothing to delete, or a build is using it") }
        let removed = DisposableSweeper.outermost(result.removed, caseInsensitive: caseInsensitive) + devices.paths
        return .success(DiskReclaimEntry(
            item: item, bytes: result.bytes + devices.bytes, outcome: .removed,
            paths: Array(removed.prefix(DiskReclaimEntry.maxPaths))))
    }
}
