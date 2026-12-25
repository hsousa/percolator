import Foundation
import PercolatorProtocol

/// `disk.reclaim` (#804, ADR 0017): what a person may free by hand. A dry run lists candidates with sizes and deletes
/// nothing; a run re-checks each named item for use when its turn comes and skips it (with a reason) if it is in use,
/// gone or no longer reclaimable.
extension SessionManager {
    public func diskReclaim(_ params: DiskReclaimParams) async throws -> DiskReclaimResult {
        let id = params.projectID
        guard !removingProjects.contains(id), let project = await store.project(id) else { throw Self.noSuchProject(id) }
        guard project.isGitRepository else {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository: nothing to reclaim")
        }
        if let sessionID = params.sessionID { return try await sessionDiskReclaim(params, session: sessionID, in: project) }
        var unique: [DiskReclaimItem] = []
        for item in params.items ?? [] where !unique.contains(item) { unique.append(item) }
        if params.dryRun {
            let candidates = await reclaimCandidates(project)
            let entries = params.items == nil ? candidates : unique.map { item in
                candidates.first { $0.item == item } ?? DiskReclaimEntry(item: item, bytes: 0, outcome: .skipped, reason: "Nothing to reclaim there now")
            }
            return DiskReclaimResult(projectID: id, dryRun: true, entries: entries, freedBytes: 0)
        }
        guard !unique.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "Name the items to reclaim") }
        var entries: [DiskReclaimEntry] = []
        for item in unique { entries.append(try await reclaim(item, in: project)) }
        dropDiskUsage(id)
        // Images are host-wide: every project's cached answer lists them.
        if entries.contains(where: { $0.item.kind == .vmImage && $0.outcome == .removed }) { dropAllDiskUsage() }
        let freed = entries.filter { $0.outcome == .removed }.map(\.bytes).reduce(0, +)
        return DiskReclaimResult(projectID: id, dryRun: false, entries: entries, freedBytes: freed)
    }

    // MARK: Candidates

    /// Every item reclaimable now, with its size: the automatic set (when it would delete something), each free slot,
    /// each idle held slot with build output, each shut-down registered simulator with caches, each VM image of another Xcode.
    private func reclaimCandidates(_ project: Project) async -> [DiskReclaimEntry] {
        var entries: [DiskReclaimEntry] = []
        let context = await disposableContext(project, rules: await disposableRules(project))
        let checkouts = await diskCheckouts(project)
        let artifacts = await cleaner?.artifacts(of: checkouts.map(\.path)) ?? [:]
        if let context {
            var targets = artifacts.values.flatMap(\.expiredSimulators).map(\.directory.path)
            for checkout in context.checkouts {
                let plan = await disposableSweeper.plan(checkout: checkout, rules: context.rules, protected: context.protected)
                let caseInsensitive = await BlockingIO.runToCompletion { plan.root.isOnCaseInsensitiveVolume }
                targets += DisposableSweeper.outermost(plan.targets, caseInsensitive: caseInsensitive).map { plan.root.path + "/" + $0 }
            }
            if !targets.isEmpty {
                let bytes = await BlockingIO.runToCompletion { [targets] in targets.map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +) }
                entries.append(DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: bytes, outcome: .candidate))
            }
        }
        for checkout in checkouts where checkout.slot == .free {
            let own = artifacts[checkout.path] ?? CheckoutArtifacts()
            let bytes = await BlockingIO.runToCompletion { Self.size(of: checkout.path, own) }
            entries.append(DiskReclaimEntry(item: DiskReclaimItem(kind: .freeSlot, path: checkout.path), bytes: bytes, outcome: .candidate))
        }
        if let context {
            for checkout in checkouts where Self.idleHeld(checkout, context: context) {
                let paths = await buildOutput(of: checkout, context: context, derivedData: artifacts[checkout.path]?.derivedData ?? [])
                guard !paths.isEmpty else { continue }
                let bytes = await BlockingIO.runToCompletion { paths.map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +) }
                entries.append(DiskReclaimEntry(item: DiskReclaimItem(kind: .slotBuildOutput, path: checkout.path), bytes: bytes, outcome: .candidate))
            }
        }
        // An expired one goes whole with the `automatic` item: never counted twice.
        for simulator in artifacts.values.flatMap(\.simulators).sorted(by: { $0.udid < $1.udid })
        where simulator.isShutDown && !simulator.isExpired {
            let caches = await BlockingIO.runToCompletion { SimulatorCaches.folders(inDevice: simulator.directory) }
            guard !caches.isEmpty else { continue }
            let bytes = await BlockingIO.runToCompletion { caches.map { DiskSizer.allocatedBytes(of: $0) }.reduce(0, +) }
            entries.append(DiskReclaimEntry(item: DiskReclaimItem(kind: .simulatorCaches, udid: simulator.udid), bytes: bytes, outcome: .candidate))
        }
        // Only an image known not to be the current Xcode's.
        for image in await vmImages?.images() ?? [] where image.current == false {
            entries.append(DiskReclaimEntry(
                item: DiskReclaimItem(kind: .vmImage, build: image.build), bytes: image.sizeBytes, outcome: .candidate))
        }
        return entries
    }

    /// A held slot nobody is using: no xcslot ticket in it and no session in it with a turn or a running task.
    private static func idleHeld(_ checkout: DiskCheckout, context: DisposableContext) -> Bool {
        checkout.slot == .held && !checkout.busy && !context.isTicketed(checkout.path, caseInsensitive: checkout.caseInsensitive)
    }

    /// A free slot's cost: the folder and the artifacts its cleanup deletes with it.
    private nonisolated static func size(of slot: String, _ artifacts: CheckoutArtifacts) -> Int64 {
        DiskSizer.allocatedBytes(of: slot)
            + artifacts.derivedData.map { DiskSizer.allocatedBytes(of: $0.path) }.reduce(0, +)
            + artifacts.simulators.map { DiskSizer.allocatedBytes(of: $0.directory.path) }.reduce(0, +)
    }

    /// A held slot's build output, outermost paths only: its declared matches with retention ignored, then its
    /// DerivedData folders.
    private func buildOutput(of checkout: DiskCheckout, context: DisposableContext, derivedData: [URL]) async -> [String] {
        let plan = await disposableSweeper.plan(
            checkout: checkout.url, rules: context.rules, protected: context.protected, ignoringRetention: true)
        let paths = DisposableSweeper.outermost(plan.targets, caseInsensitive: checkout.caseInsensitive).map { plan.root.path + "/" + $0 }
        return paths + derivedData.map(\.path)
    }

    // MARK: Run

    /// Throws `notFound` once a removal of the project started: checked right before each deletion (no await between),
    /// so nothing reloads or trashes a removed project's pool.
    private func ensureNotRemoving(_ id: ProjectID) throws {
        if removingProjects.contains(id) { throw Self.noSuchProject(id) }
    }

    private func reclaim(_ item: DiskReclaimItem, in project: Project) async throws -> DiskReclaimEntry {
        func skipped(_ reason: String) -> DiskReclaimEntry { DiskReclaimEntry(item: item, bytes: 0, outcome: .skipped, reason: reason) }
        func done(_ bytes: Int64, removedAny: Bool, otherwise reason: String) -> DiskReclaimEntry {
            removedAny ? DiskReclaimEntry(item: item, bytes: bytes, outcome: .removed) : skipped(reason)
        }
        try ensureNotRemoving(project.id)
        switch item.kind {
        case .automatic:
            // Queued like a daemon sweep: never two deleters over the same matches.
            let result = await serializedWithDisposableSweeps(project.id) { await self.reclaimAutomatic(project) }
            switch result {
            case .gone: throw Self.noSuchProject(project.id)
            case .unknown: return skipped("Couldn't tell what is in use (git or xcslot unreadable)")
            case let .swept(bytes, removedAny): return done(bytes, removedAny: removedAny, otherwise: "Nothing to delete, or a build is using it")
            }
        case .freeSlot:
            if let path = item.path, let queue = await mergeQueue?.checkout(project.id), queue.path == path {
                let own = await cleaner?.artifacts(of: [path])[path] ?? CheckoutArtifacts()
                let bytes = await BlockingIO.runToCompletion { Self.size(of: path, own) }
                try ensureNotRemoving(project.id)
                guard await mergeQueue?.remove(project.id, .ifIdle) == true else { return skipped("The merge queue is working in it") }
                return DiskReclaimEntry(item: item, bytes: bytes, outcome: .removed)
            }
            guard let path = item.path, let slot = poolSlot(at: path, in: project.id) else { return skipped("Not a slot of this project") }
            guard let checkout = await diskCheckouts(project).first(where: { $0.path == slot.path }), checkout.slot == .free else {
                return skipped("The slot is in use")
            }
            let own = await cleaner?.artifacts(of: [checkout.path])[checkout.path] ?? CheckoutArtifacts()
            let bytes = await BlockingIO.runToCompletion { Self.size(of: checkout.path, own) }
            try ensureNotRemoving(project.id)
            guard await trashSlot(slot, project: project, reason: "Reclaimed", onlyIfFree: true) else { return skipped("The slot is in use") }
            return DiskReclaimEntry(item: item, bytes: bytes, outcome: .removed)
        case .slotBuildOutput:
            guard let path = item.path, let slot = poolSlot(at: path, in: project.id),
                  let checkout = await diskCheckouts(project).first(where: { $0.path == slot.path }),
                  checkout.slot == .held else { return skipped("Not a held slot of this project") }
            guard let context = await disposableContext(project, rules: await disposableRules(project)) else {
                return skipped("Couldn't tell what is in use (git or xcslot unreadable)")
            }
            guard !context.isTicketed(checkout.path, caseInsensitive: checkout.caseInsensitive) else {
                return skipped("A build is queued or running in it")
            }
            guard !checkout.busy else { return skipped("Its session is working") }
            var freed: Int64 = 0
            var removedAny = false
            let plan = await disposableSweeper.plan(
                checkout: checkout.url, rules: context.rules, protected: context.protected, ignoringRetention: true)
            try ensureNotRemoving(project.id)
            let matched = await BlockingIO.runToCompletion { ReclaimDeletion.matches(plan.targets, in: plan.root) }
            freed += matched.bytes
            removedAny = matched.removedAny
            let derived = await cleaner?.artifacts(of: [checkout.path])[checkout.path]?.derivedData ?? []
            try ensureNotRemoving(project.id)
            let result = await BlockingIO.runToCompletion { ReclaimDeletion.folders(derived.map(\.path)) }
            return done(freed + result.bytes, removedAny: removedAny || result.removedAny, otherwise: "Nothing to delete, or in use")
        case .vmImage:
            // Read again now: Xcode may have switched since the dry run.
            guard let vmImages, let build = item.build else { return skipped("No such VM image") }
            guard let list = await vmImages.images() else { return skipped("Couldn't read the host's VM images") }
            guard let image = list.first(where: { $0.build == build }) else { return skipped("No such VM image") }
            guard let current = image.current else { return skipped("Couldn't tell this host's Xcode build") }
            guard !current else { return skipped("It is the current Xcode's image") }
            try ensureNotRemoving(project.id)
            if let reason = await vmImages.delete(build: build) { return skipped(reason) }
            return DiskReclaimEntry(item: item, bytes: image.sizeBytes, outcome: .removed)
        case .simulatorCaches:
            let checkouts = await diskCheckouts(project)
            let artifacts = await cleaner?.artifacts(of: checkouts.map(\.path)) ?? [:]
            guard let udid = item.udid, let simulator = artifacts.values.flatMap(\.simulators).first(where: { $0.udid == udid }) else {
                return skipped("Not a simulator of this project")
            }
            guard simulator.isShutDown else { return skipped("The simulator isn't shut down") }
            try ensureNotRemoving(project.id)
            let result = await BlockingIO.runToCompletion { ReclaimDeletion.folders(SimulatorCaches.folders(inDevice: simulator.directory)) }
            return done(result.bytes, removedAny: result.removedAny, otherwise: "No caches to delete")
        }
    }

    private enum AutomaticOutcome: Sendable {
        case gone, unknown
        case swept(bytes: Int64, removedAny: Bool)
    }

    /// The daemon sweep, measuring what it deletes (run in the project's sweep queue).
    private func reclaimAutomatic(_ project: Project) async -> AutomaticOutcome {
        guard !removingProjects.contains(project.id) else { return .gone }
        let rules = await disposableRules(project)
        let expired = await expiredSimulators(of: await diskCheckouts(project)).values.flatMap { $0 }
        guard let context = await disposableContext(project, rules: rules) else { return .unknown }
        var freed: Int64 = 0
        var removedAny = false
        for checkout in context.checkouts {
            let plan = await disposableSweeper.plan(checkout: checkout, rules: rules, protected: context.protected)
            guard !removingProjects.contains(project.id) else { return .gone }
            let result = await BlockingIO.runToCompletion { ReclaimDeletion.matches(plan.targets, in: plan.root) }
            freed += result.bytes
            removedAny = removedAny || result.removedAny
        }
        guard !removingProjects.contains(project.id) else { return .gone }
        let devices = await deleteExpiredSimulators(expired)
        return .swept(bytes: freed + devices.bytes, removedAny: removedAny || !devices.paths.isEmpty)
    }

    // MARK: Expired simulators

    /// The expired private simulators (#1019) of each of `checkouts`, by checkout path.
    func expiredSimulators(of checkouts: [DiskCheckout]) async -> [String: [RegisteredSimulator]] {
        (await cleaner?.artifacts(of: checkouts.map(\.path)) ?? [:]).mapValues(\.expiredSimulators)
    }

    /// Deletes those of `simulators` still expired: what their folders held, and the folders gone.
    func deleteExpiredSimulators(_ simulators: [RegisteredSimulator]) async -> (bytes: Int64, paths: [String]) {
        guard let cleaner, !simulators.isEmpty else { return (0, []) }
        // Measured first: nothing is left to measure afterwards.
        let sizes = await BlockingIO.runToCompletion {
            simulators.map { (simulator: $0, bytes: DiskSizer.allocatedBytes(of: $0.directory.path)) }
        }
        let gone = await cleaner.deleteExpiredSimulators(Set(simulators.map(\.udid)))
        let deleted = sizes.filter { gone.contains($0.simulator.udid) }
        return (deleted.map(\.bytes).reduce(0, +), deleted.map(\.simulator.directory.path))
    }

    /// Runs `work` as the project's newest disposable sweep: after the cleanups and sweeps queued before it, and before
    /// any queued after it.
    func serializedWithDisposableSweeps<T: Sendable>(_ id: ProjectID, _ work: @escaping @Sendable () async -> T) async -> T {
        let cleanups = worktreeCleanups[id]?.task
        let previous = disposableSweeps[id]
        let task = Task {
            await cleanups?.value
            await previous?.value
            return await work()
        }
        disposableSweeps[id] = Task { _ = await task.value }
        return await task.value
    }
}
