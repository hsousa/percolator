import Foundation
import PercolatorProtocol

/// One checkout of a project as `disk.usage`/`disk.reclaim` see it (#804).
struct DiskCheckout: Sendable {
    /// Canonical.
    var path: String
    var caseInsensitive: Bool
    var sessionIDs: [SessionID]
    var slot: DiskSlotState?
    /// A session working in it has a turn, a pending request or a running task: its build output may be being written.
    var busy: Bool

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

/// `disk.usage` (#804, ADR 0017): sizes are computed only on request, in a background scan whose result is cached with a
/// timestamp; a request during a scan joins it. Nothing here deletes.
extension SessionManager {
    func setVMImages(_ images: (any VMImageManaging)?) { vmImages = images }

    func setDiskScanHookForTesting(_ hook: (@Sendable () async -> Void)?) { diskScanHook = hook }

    static func noSuchProject(_ id: ProjectID) -> ProtocolError { ProtocolError(code: .notFound, message: "No such project \(id)") }

    public func diskUsage(_ params: DiskUsageParams) async throws -> DiskUsage {
        let id = params.projectID
        guard !removingProjects.contains(id), let project = await store.project(id) else { throw Self.noSuchProject(id) }
        if let sessionID = params.sessionID { return try await sessionDiskUsage(session: sessionID, in: project) }
        if let scan = diskUsageScans[id] {
            diskUsageJoins += 1
            return try await scan.value
        }
        if params.refresh != true, let cached = diskUsageCache[id] { return cached }
        let generation = diskUsageGenerations[id, default: 0]
        let scan = Task { try await self.scanDiskUsage(id) }
        diskUsageScans[id] = scan
        let result = await scan.result
        if diskUsageScans[id] == scan { diskUsageScans[id] = nil }
        let usage = try result.get()
        // A removal that started meanwhile drops the project's cache: never refill it.
        guard !removingProjects.contains(id), await store.project(id) != nil else { throw Self.noSuchProject(id) }
        // A reclaim that ran meanwhile made this scan stale: answered, never cached.
        if diskUsageGenerations[id, default: 0] == generation { diskUsageCache[id] = usage }
        return usage
    }

    /// Every project's: the VM images they all list changed.
    func dropAllDiskUsage() {
        for id in Set(diskUsageCache.keys).union(diskUsageScans.keys) { dropDiskUsage(id) }
    }

    /// Forgets the project's cached usage (a reclaim changed it, the project is gone); a scan already running when this
    /// happens never fills the cache.
    func dropDiskUsage(_ id: ProjectID) {
        diskUsageCache[id] = nil
        diskUsageGenerations[id, default: 0] += 1
    }

    private func scanDiskUsage(_ id: ProjectID) async throws -> DiskUsage {
        await diskScanHook?()
        guard let project = await store.project(id) else { throw Self.noSuchProject(id) }
        let checkouts = await diskCheckouts(project)
        let context = project.isGitRepository ? await disposableContext(project, rules: await disposableRules(project)) : nil
        let artifacts = await cleaner?.artifacts(of: checkouts.map(\.path)) ?? [:]
        // Beside the sizing: `xcslot` may take its whole timeout.
        async let images = vmImages?.images()
        var measured: [DiskCheckoutUsage] = []
        for (index, checkout) in checkouts.enumerated() {
            let own = artifacts[checkout.path] ?? CheckoutArtifacts()
            var disposable: [String] = []
            var vmResultsNotIgnored = false
            if let context {
                let plan = await disposableSweeper.plan(checkout: checkout.url, rules: context.rules, protected: context.protected)
                disposable = DisposableSweeper.outermost(plan.targets, caseInsensitive: checkout.caseInsensitive)
                    .map { plan.root.path + "/" + $0 }
                vmResultsNotIgnored = plan.vmResultsNotIgnored
            }
            // A non-git project has no prune to take them (the daemon's sweep still does).
            if project.isGitRepository { disposable += own.expiredSimulators.map(\.directory.path) }
            let sizes = await BlockingIO.runToCompletion { [disposable] in
                (
                    worktree: DiskSizer.allocatedBytes(of: checkout.path, skipNestedCheckouts: true),
                    derivedData: own.derivedData.map { DiskSizer.allocatedBytes(of: $0.path) }.reduce(0, +),
                    simulators: own.simulators.map { DiskSizer.allocatedBytes(of: $0.directory.path) }.reduce(0, +),
                    disposable: disposable.map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +)
                )
            }
            let terminalMemory = await terminals.mirrorMemory(of: Set(checkout.sessionIDs))
            measured.append(DiskCheckoutUsage(
                path: checkout.path, sessionIDs: checkout.sessionIDs, slot: checkout.slot, worktreeBytes: sizes.worktree,
                derivedDataBytes: sizes.derivedData, simulatorBytes: sizes.simulators, disposableBytes: sizes.disposable,
                vmResultsNotIgnored: vmResultsNotIgnored ? true : nil, terminalMemoryBytes: terminalMemory > 0 ? terminalMemory : nil
            ))
            await store.publishNotice(.diskUsageProgress(DiskUsageProgress(projectID: id, done: index + 1, total: checkouts.count)))
        }
        let volumes = await diskVolumes(of: checkouts.map(\.url))
        // Host-wide, never reclaimable (#868): the only copy of conversation history.
        let database = await BlockingIO.runToCompletion { [paths] in ConversationLog.sizes(paths: paths) }
        let listed = await images ?? nil
        return DiskUsage(
            projectID: id, scannedAt: now(), volumes: volumes, checkouts: measured, databaseBytes: database.database,
            databaseBackupBytes: database.backups, vmImages: listed?.isEmpty == false ? listed : nil
        )
    }

    /// The volumes holding `folders` (deduped by mount point, unreadable ones left out), each with its `disk.lowSpace`
    /// threshold (global config, read now; nil when off).
    func diskVolumes(of folders: [URL]) async -> [DiskVolumeUsage] {
        let reader = volumeSpace
        let loader = configs.loader
        return await BlockingIO.runToCompletion {
            let configuredGB = loader.load(repositoryRoot: nil).config.lowSpaceGB
            var seen = Set<String>()
            return folders.compactMap { folder -> DiskVolumeUsage? in
                guard let space = reader.space(of: folder), seen.insert(space.mountPath).inserted else { return nil }
                return DiskVolumeUsage(
                    path: space.mountPath, freeBytes: space.free, totalBytes: space.total,
                    lowSpaceBytes: LowSpaceThreshold.bytes(configuredGB: configuredGB, total: space.total))
            }
        }
    }

    /// The project's checkouts: its root (first, when it exists), then every pool slot, every working session's
    /// workspace and the merge queue's worktree by path (canonical, existing, deduped). A slot is held while the pool says so or a session works in it.
    func diskCheckouts(_ project: Project) async -> [DiskCheckout] {
        let sessions = Self.workingSessions(of: project.id, in: await store.snapshot.sessions)
        let slots = poolSlots(project.id)
        // Not a pool slot, shown as one: free (reclaimable) between entries, held and busy while the queue works in it.
        let queue = await mergeQueue?.checkout(project.id)
        let rootPath = project.path
        let workspaces = sessions.map { (id: $0.id, busy: Self.isBusy($0), workspace: $0.workspace(in: project)) }
        return await BlockingIO.runToCompletion {
            var byKey: [String: DiskCheckout] = [:]
            var order: [String] = []
            func add(_ url: URL, session: (id: SessionID, busy: Bool)?, slot: WorktreePoolSlot?) {
                guard let folder = Self.existingFolder(url) else { return }
                if byKey[folder.key] == nil {
                    byKey[folder.key] = DiskCheckout(
                        path: folder.url.path, caseInsensitive: folder.caseInsensitive, sessionIDs: [], slot: nil, busy: false)
                    order.append(folder.key)
                }
                if let session {
                    byKey[folder.key]?.sessionIDs.append(session.id)
                    if session.busy { byKey[folder.key]?.busy = true }
                }
                if let slot { byKey[folder.key]?.slot = slot.isFree ? .free : .held }
            }
            add(URL(fileURLWithPath: rootPath, isDirectory: true), session: nil, slot: nil)
            let rootKey = order.first
            for slot in slots { add(URL(fileURLWithPath: slot.path, isDirectory: true), session: nil, slot: slot) }
            for entry in workspaces { add(entry.workspace, session: (entry.id, entry.busy), slot: nil) }
            if let queue {
                let folder = URL(fileURLWithPath: queue.path, isDirectory: true)
                add(folder, session: nil, slot: nil)
                if let key = Self.existingFolder(folder)?.key {
                    byKey[key]?.slot = queue.isWorking ? .held : .free
                    byKey[key]?.busy = queue.isWorking
                }
            }
            let root = rootKey.flatMap { byKey[$0] }
            let rest = order.filter { $0 != rootKey }.compactMap { byKey[$0] }.map { checkout -> DiskCheckout in
                var checkout = checkout
                if checkout.slot == .free, !checkout.sessionIDs.isEmpty { checkout.slot = .held }
                return checkout
            }
            return (root.map { [$0] } ?? []) + rest.sorted { $0.path < $1.path }
        }
    }

    /// A turn running or waiting on the person, or a background task still running, in any of the session's agents.
    nonisolated static func isBusy(_ session: Session) -> Bool {
        session.status == .running || session.status == .waiting
            || session.agents.contains { $0.turn != nil || ($0.runningTasks ?? 0) > 0 }
    }
}
