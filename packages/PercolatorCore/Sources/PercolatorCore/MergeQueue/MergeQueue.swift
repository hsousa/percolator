import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// What the merge queue asks of the rest of the daemon.
struct MergeQueueHost: Sendable {
    /// The person's approval for the project as it stands now; nil: none, nothing lands.
    var approval: @Sendable (ProjectID) async -> MergeQueueApproval?
    /// Hands a returned entry to its session. False: not now (kept, offered again by `deliverReturned` and at start).
    var returned: @Sendable (MergeQueueEntry) async -> Bool = { _ in false }
    /// After a landing, the session's checkout already moved. May repeat for one entry after a restart.
    var landed: @Sendable (MergeQueueEntry) async -> Void = { _ in }
    var paused: @Sendable (ProjectID, MergeQueuePause) async -> Void = { _, _ in }
    /// The project's queue starts or stops working (keeps the Mac awake).
    var working: @Sendable (ProjectID, Bool) async -> Void = { _, _ in }
    /// Puts the builds of a checkout first for some minutes.
    var prioritize: @Sendable (_ checkout: String, _ minutes: Int) async -> Void = { _, _ in }
    /// Whether a build of the checkout is queued or running.
    var isBuilding: @Sendable (_ checkout: String) async -> Bool = { _ in false }
}

extension MergeQueueHost {
    /// The daemon's own services behind the queue.
    mutating func connect(slots: SlotMonitor, keepAwake: KeepAwake?) {
        working = { [weak keepAwake] in await keepAwake?.setLanding($0, $1) }
        prioritize = { [weak slots] in await slots?.prioritize(checkout: $0, minutes: $1) }
        isBuilding = { [weak slots] in await slots?.hasBuild(in: $0) ?? false }
    }
}

/// Lands sessions' branches one at a time per project (#1590, ADR 0061): rebase onto the remote's default branch in the
/// queue's own worktree, verify, push. Read `docs/internals/merge-queue.md` before changing the order of its steps.
///
/// Every state change is on disk before it takes effect (`change`). Whoever takes a running entry back (`remove`, a newer
/// submission, `pause`, `stop`) changes its state and cancels its run in one actor turn; a run changes its entry only
/// through `update`, which throws once cancelled: so the last check before a push and the stored intent are one step.
actor MergeQueue {
    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "merge-queue")
    /// Pushes per entry while the branch keeps moving.
    static let maxPushes = 3
    /// Resubmissions in a row that go next.
    static let maxReturns = 3
    /// Waits before the command is run again after answering 75; then the queue pauses.
    static let couldNotRunGaps: [Duration] = [.seconds(60), .seconds(5 * 60), .seconds(15 * 60)]
    /// How long the queue's worktree is kept without use.
    static let idleLimit: TimeInterval = 7 * 86_400
    static let keptEntries = 100
    static let keptLogs = 20

    enum Job: Equatable {
        case entry(String)
        /// The target branch alone, after two sessions failed in a row.
        case target
    }

    struct ProjectQueue {
        var record: MergeQueueRecord
        var entries: [MergeQueueEntry]
        var runner: Task<Void, Never>?
        var current: (job: Job, task: Task<Void, Never>)?
        /// Its worktree is being removed: no run starts.
        var maintenance: Task<Bool, Never>?
        /// Its project is being removed.
        var isRemoving = false
        /// The project's folder, once it is being removed: its refs go after the project's row.
        var repository: URL?
    }

    /// Stops the queue with a pause.
    struct Halt: Error {
        var reason: MergeQueuePause.Reason
        var message: String
        var output: String?
    }

    private let executorQueue = DispatchSerialQueue(label: "dev.percolator.daemon.merge-queue", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { executorQueue.asUnownedSerialExecutor() }

    let manager: SessionManager
    let worktrees: WorktreeService
    let host: MergeQueueHost
    let root: URL
    /// The daemon's process groups: setup and verify commands die with it, a push doesn't.
    let registry: ProcessGroupRegistry
    /// Stops while the Mac sleeps (`SuspendingClock`), so sleep is never taken for a stalled command.
    let clock: any Clock<Duration>
    let now: @Sendable () -> Date
    private let store: MergeQueueStore
    var queues: [ProjectID: ProjectQueue] = [:]
    private var isStarted = false
    private(set) var isStopping = false
    private var delivering: Set<ProjectID> = []
    /// Asked for while one was under way, which may have passed the entry already.
    private var redeliver: Set<ProjectID> = []
    /// Worktree paths removed this run: their cleanup deletes build leftovers by path, so none is used again.
    var retiredCheckouts: Set<String> = []
    /// Test seam: runs at named points of a run.
    var hook: (@Sendable (HookPoint, MergeQueueEntry) async -> Void)?

    enum HookPoint: Sendable { case couldNotRun, beforePush, intentStored, pushStarted, beforeSettle }

    init(
        manager: SessionManager, worktrees: WorktreeService, database: DaemonDatabase?, paths: PercolatorPaths, host: MergeQueueHost,
        registry: ProcessGroupRegistry = .shared, clock: any Clock<Duration> = SuspendingClock(), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.manager = manager
        self.worktrees = worktrees
        self.host = host
        self.registry = registry
        self.clock = clock
        self.now = now
        root = paths.mergeQueueRoot
        store = MergeQueueStore(database: database)
    }

    func setHook(_ hook: (@Sendable (HookPoint, MergeQueueEntry) async -> Void)?) { self.hook = hook }

    // MARK: Lifecycle

    /// Goes on where the last daemon stopped, in every project. Called after `ProcessGroupLedger.reapOrphans` (commands a
    /// crash left are gone; a push is not).
    func start() async {
        guard !isStarted, !isStopping else { return }
        isStarted = true
        for project in await manager.store.projects where project.isGitRepository {
            do {
                try change(project.id) { _, entries in
                    Self.takeBack(&entries)
                }
            } catch {
                Self.logger.error("The merge queue of \(project.id, privacy: .public) stays off: \(String(describing: error), privacy: .public)")
                continue
            }
            kick(project.id)
        }
    }

    /// Ends what runs: a command is killed, a started push goes on by itself and the next start waits for it.
    func stop() async {
        isStopping = true
        for queue in queues.values { queue.current?.task.cancel() }
        for queue in queues.values { await queue.runner?.value }
    }

    /// Returns once the project's queue has nothing it can do now.
    func waitUntilIdle(_ id: ProjectID) async {
        while let runner = queues[id]?.runner { await runner.value }
    }

    /// For `SessionManager.setMergeQueue`.
    nonisolated var checkouts: MergeQueueCheckouts {
        MergeQueueCheckouts(
            checkout: { [weak self] in await self?.checkout(of: $0) },
            remove: { [weak self] in await self?.removeCheckout(of: $0, $1) ?? false },
            projectRemoval: { [weak self] in await self?.projectRemoval(of: $0, committed: $1) })
    }

    // MARK: Requests

    /// The project's queue: its pause and every entry kept, waiting ones in landing order after the running one.
    func snapshot(_ id: ProjectID) throws -> (record: MergeQueueRecord, entries: [MergeQueueEntry]) {
        let queue = try loaded(id)
        let live = queue.entries.filter(\.state.isLive)
            .sorted { ($0.state.isRunning ? 0 : 1, $0.position) < ($1.state.isRunning ? 0 : 1, $1.position) }
        let past = queue.entries.filter { !$0.state.isLive }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        return (queue.record, live + past)
    }

    /// Queues the session's `HEAD`. A session has one entry: submitting again replaces it in its place (a running one stops
    /// and the new commit goes next); after a return it goes next, `maxReturns` times in a row, then to the back. A push
    /// already started can't be replaced: the new commit queues behind.
    func submit(_ submission: MergeQueueSubmission) async throws -> MergeQueueEntry {
        guard let session = await manager.store.session(submission.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(submission.sessionID)")
        }
        guard let approval = await host.approval(session.projectID) else {
            throw ProtocolError(code: .invalidRequest, message: "Landing through the merge queue isn't approved for this project")
        }
        let target = approval.target
        let (project, commit) = try await manager.submittable(submission.sessionID, target: target)
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        guard try await isApproved(target, repository: repository) else {
            throw ProtocolError(code: .invalidRequest, message: "\(target.remote) no longer points where the approval says")
        }
        // As last fetched: the run reads the remote again.
        let tip = try? await worktrees.resolveCommit(target.trackingRef, repository: repository)
        if let tip, try await worktrees.isAncestor(commit, of: tip, repository: repository) {
            throw ProtocolError(code: .invalidRequest, message: "Nothing to land: \(target.branch) already has this commit")
        }
        var verifiedBase: String?
        if submission.verified, let tip { verifiedBase = try? await worktrees.mergeBase(commit, tip, repository: repository) }
        var entry = MergeQueueEntry(
            id: UUID().uuidString.lowercased(), projectID: project.id, sessionID: submission.sessionID, agentID: submission.agentID,
            commit: commit, verified: submission.verified, verifiedBase: verifiedBase, outcome: submission.outcome, position: 0,
            state: .waiting, submittedAt: now())
        do {
            try await worktrees.keepSubmitted(commit, entry: entry.id, repository: repository)
        } catch {
            throw ProtocolError(code: .gitFailed, message: "Couldn't keep the submitted commit: \(error)")
        }
        let replaced: MergeQueueEntry?
        do {
            (entry, replaced) = try insert(entry)
        } catch {
            await release(entry, repository: repository)
            throw error
        }
        if let replaced { await release(replaced, repository: repository) }
        kick(project.id)
        return entry
    }

    /// Takes the entry out of the queue. False when it already left it or its push has started: it lands or returns.
    func remove(_ entryID: String, in id: ProjectID) async throws -> Bool {
        guard let entry = try loaded(id).entries.first(where: { $0.id == entryID }), entry.state.isLive, entry.state != .pushing else { return false }
        try change(id) { [now = now()] _, entries in
            guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
            entries[index].state = .removed
            entries[index].finishedAt = now
        }
        cancelRun(of: entryID, in: id)
        await releaseEntry(entry)
        return true
    }

    /// The person's pause: a run stops and waits again in its place; a started push finishes.
    func pause(_ id: ProjectID) throws {
        guard try loaded(id).record.pause == nil else { return }
        try setPause(id, MergeQueuePause(reason: .person, message: "Paused", at: now()))
        guard let current = queues[id]?.current else { return }
        if case .entry(let entryID) = current.job, entry(entryID, in: id)?.state == .pushing { return }
        current.task.cancel()
    }

    func resume(_ id: ProjectID) throws {
        try change(id) { record, entries in
            record.pause = nil
            for index in entries.indices where entries[index].state.isLive { entries[index].pushes = 0 }
        }
        kick(id)
    }

    /// Offers returned entries to their sessions again (one can take a turn now). Not while a check of the target alone is
    /// due: it may be what fails.
    func deliverReturned(_ id: ProjectID) async {
        guard (try? loaded(id)) != nil else { return }
        guard delivering.insert(id).inserted else {
            redeliver.insert(id)
            return
        }
        defer { delivering.remove(id) }
        repeat {
            redeliver.remove(id)
            for entry in queues[id]?.entries ?? [] where entry.undelivered {
                guard let queue = queues[id], !queue.isRemoving, !isStopping, !queue.record.checksTarget || queue.record.pause != nil else { return }
                guard self.entry(entry.id, in: id)?.undelivered == true, await host.returned(entry) else { continue }
                try? change(id) { _, entries in
                    if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].undelivered = false }
                }
            }
        } while redeliver.contains(id)
    }

    // MARK: State

    func loaded(_ id: ProjectID) throws -> ProjectQueue {
        if let queue = queues[id] { return queue }
        let (record, entries) = try store.load(id)
        let queue = ProjectQueue(record: record, entries: entries)
        queues[id] = queue
        return queue
    }

    func entry(_ entryID: String, in id: ProjectID) -> MergeQueueEntry? { queues[id]?.entries.first { $0.id == entryID } }

    /// Applies `body` on disk, then in memory; a failed write changes neither.
    func change(_ id: ProjectID, _ body: (inout MergeQueueRecord, inout [MergeQueueEntry]) -> Void) throws {
        let before = try loaded(id)
        var record = before.record
        var entries = before.entries
        body(&record, &entries)
        let old = Dictionary(before.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = entries.filter { old[$0.id] != $0 }
        let deleted = Set(old.keys).subtracting(entries.map(\.id))
        guard record != before.record || !changed.isEmpty || !deleted.isEmpty else { return }
        try store.save(id, record: record, entries: changed, deleting: Array(deleted))
        queues[id]?.record = record
        queues[id]?.entries = entries
    }

    /// A run's change of its entry; throws `CancellationError` once somebody took the entry back.
    func update(_ entryID: String, in id: ProjectID, _ body: (inout MergeQueueRecord, inout MergeQueueEntry) -> Void) throws {
        try Task.checkCancellation()
        guard entry(entryID, in: id)?.state.isLive == true else { throw CancellationError() }
        try change(id) { record, entries in
            if let index = entries.firstIndex(where: { $0.id == entryID }) { body(&record, &entries[index]) }
        }
    }

    /// Places `new` (see `submit`) and takes out the session's entry it replaces.
    private func insert(_ new: MergeQueueEntry) throws -> (MergeQueueEntry, replaced: MergeQueueEntry?) {
        let id = new.projectID
        let queue = try loaded(id)
        guard !queue.isRemoving, !isStopping else { throw ProtocolError(code: .invalidRequest, message: "The project is being removed") }
        let mine = queue.entries.filter { $0.sessionID == new.sessionID }
        let replaced = mine.first { $0.state.isLive && $0.state != .pushing }
        let positions = queue.entries.filter(\.state.isLive).map(\.position)
        let next = (positions.min() ?? 0) - 1, last = (positions.max() ?? 0) + 1
        var entry = new
        if let replaced {
            entry.position = replaced.state == .waiting ? replaced.position : next
            entry.returns = replaced.returns
        } else {
            entry.position = last
            let latest = mine.max { $0.submittedAt < $1.submittedAt }
            if let latest, latest.state == .returned, latest.returns < Self.maxReturns {
                entry.position = next
                entry.returns = latest.returns + 1
            }
        }
        try change(id) { [entry] _, entries in
            entries.removeAll { $0.id == replaced?.id }
            // The session moved on: what it was not told yet no longer matters.
            for index in entries.indices where entries[index].sessionID == entry.sessionID { entries[index].undelivered = false }
            entries.append(entry)
        }
        if let replaced { cancelRun(of: replaced.id, in: id) }
        return (entry, replaced)
    }

    private func cancelRun(of entryID: String, in id: ProjectID) {
        if let current = queues[id]?.current, current.job == .entry(entryID) { current.task.cancel() }
    }

    private func setPause(_ id: ProjectID, _ pause: MergeQueuePause) throws {
        try change(id) { record, entries in
            record.pause = pause
            Self.takeBack(&entries)
        }
    }

    /// A run cut short before its push waits again, ahead of everything submitted meanwhile.
    private static func takeBack(_ entries: inout [MergeQueueEntry]) {
        let first = entries.filter(\.state.isLive).map(\.position).min() ?? 0
        for index in entries.indices where entries[index].state.isRunning && entries[index].state != .pushing {
            entries[index].state = .waiting
            entries[index].position = first - 1
        }
    }

    /// Pauses for `halt`; a pause that can't be stored still holds until the daemon ends.
    private func pause(_ id: ProjectID, for halt: Halt) async {
        let pause = MergeQueuePause(reason: halt.reason, message: halt.message, output: halt.output, at: now())
        Self.logger.notice("Merge queue of \(id, privacy: .public) paused: \(halt.message, privacy: .public)")
        do {
            try setPause(id, pause)
        } catch {
            Self.logger.error("Couldn't store the pause: \(String(describing: error), privacy: .public)")
            queues[id]?.record.pause = pause
        }
        await host.paused(id, pause)
    }

    // MARK: Runner

    private func kick(_ id: ProjectID) {
        guard isStarted, !isStopping, let queue = queues[id], queue.runner == nil, queue.maintenance == nil, !queue.isRemoving,
              nextJob(id) != nil || queue.entries.contains(where: { $0.unsettled || $0.undelivered }) else { return }
        queues[id]?.runner = Task { await self.work(id) }
    }

    /// A push cut short comes first (it may have landed; one that may still run is waited for even while paused), then a due
    /// check of the target, then the entries in order.
    private func nextJob(_ id: ProjectID) -> Job? {
        guard !isStopping, let queue = queues[id], !queue.isRemoving else { return nil }
        if let pushing = queue.entries.first(where: { $0.state == .pushing }), queue.record.pause == nil || pushing.push != nil {
            return .entry(pushing.id)
        }
        guard queue.record.pause == nil else { return nil }
        if queue.record.checksTarget { return .target }
        return queue.entries.filter { $0.state == .waiting }.min { $0.position < $1.position }.map { .entry($0.id) }
    }

    private func work(_ id: ProjectID) async {
        await host.working(id, true)
        await settleLanded(id)
        await deliverReturned(id)
        while let job = nextJob(id) {
            let task = Task { await self.run(job, in: id) }
            queues[id]?.current = (job, task)
            await task.value
            queues[id]?.current = nil
            await settleLanded(id)
            await deliverReturned(id)
            await prune(id)
        }
        await host.working(id, false)
        queues[id]?.runner = nil
        // Work that came while the runner was ending; entries only waiting for their session don't start another round.
        if nextJob(id) != nil { kick(id) }
    }

    private func run(_ job: Job, in id: ProjectID) async {
        do {
            switch job {
            case .entry(let entryID): try await land(entryID, in: id)
            case .target: try await checkTarget(of: id)
            }
        } catch {
            // Cancelled: whoever did it set the state.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            await pause(id, for: error as? Halt ?? Halt(reason: .internalFailure, message: String(describing: error)))
        }
    }

    /// Moves landed entries' sessions and tells the host; again after a restart that cut it short.
    private func settleLanded(_ id: ProjectID) async {
        for entry in queues[id]?.entries ?? [] where entry.unsettled {
            await hook?(.beforeSettle, entry)
            guard !isStopping else { return }
            var settled = entry
            let move = await manager.moveSessionToLanded(entry.sessionID, submitted: entry.commit, landed: entry.head ?? entry.commit)
            if case .kept(let reason) = move {
                Self.logger.notice("\(entry.sessionID, privacy: .public) stays where it is after landing: \(reason, privacy: .public)")
            }
            settled.movedCheckout = move == .moved
            await host.landed(settled)
            settled.unsettled = false
            try? change(id) { [settled] _, entries in
                if let index = entries.firstIndex(where: { $0.id == settled.id }) { entries[index] = settled }
            }
            await releaseEntry(entry)
        }
    }

    /// Ends an entry that has a project still.
    func releaseEntry(_ entry: MergeQueueEntry) async {
        guard let project = await manager.store.project(entry.projectID) else { return }
        await release(entry, repository: URL(fileURLWithPath: project.path, isDirectory: true))
    }

    /// Lets git prune the submitted commit; a failure only keeps it.
    private func release(_ entry: MergeQueueEntry, repository: URL) async {
        do {
            try await worktrees.releaseSubmitted(entry: entry.id, repository: repository)
        } catch {
            Self.logger.notice("Couldn't delete \(MergeQueueEntry.ref(entry.id), privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Whether the approved remote still pushes to the approved place, and nowhere else.
    func isApproved(_ target: MergeQueueTarget, repository: URL) async throws -> Bool {
        do {
            return try await worktrees.pushURLs(remote: target.remote, repository: repository) == [target.url]
        } catch is GitError {
            return false
        }
    }

    // MARK: Files

    func folder(_ id: ProjectID) -> URL { Self.folder(id, in: root) }

    private static func folder(_ id: ProjectID, in root: URL) -> URL {
        root.appending(path: PercolatorPaths.isSafeFileName(id.local) ? id.local : "invalid-project-id", directoryHint: .isDirectory)
    }

    /// The worktrees in a project's folder under `root` (canonical paths), known to a queue or not. Blocking.
    static func checkouts(in root: URL, of id: ProjectID) -> [String] {
        let folder = folder(id, in: root).canonicalized
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0 == "queue" || $0.hasPrefix("queue-") }.sorted().map { folder.appending(path: $0).path }
    }

    /// Setup, verify and push logs of one entry (`target` for a check of the target branch).
    nonisolated static let targetLogs = "target"
    func logs(_ name: String, in id: ProjectID) -> URL {
        folder(id).appending(path: "logs/\(name)", directoryHint: .isDirectory)
    }

    /// Keeps the newest `keptEntries` entries that left the queue, `keptLogs` of them with their logs.
    private func prune(_ id: ProjectID) async {
        let past = (queues[id]?.entries ?? []).filter { !$0.state.isLive && !$0.undelivered && !$0.unsettled }
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        let logs = past.dropFirst(Self.keptLogs).map { self.logs($0.id, in: id) }
        if !logs.isEmpty { await BlockingIO.runToCompletion { for folder in logs { try? FileManager.default.removeItem(at: folder) } } }
        let old = Set(past.dropFirst(Self.keptEntries).map(\.id))
        if !old.isEmpty { try? change(id) { _, entries in entries.removeAll { old.contains($0.id) } } }
    }

    // MARK: Worktree

    func isRemoving(_ id: ProjectID) -> Bool { queues[id]?.isRemoving == true }

    private func checkout(of id: ProjectID) -> (path: String, isWorking: Bool)? {
        guard let queue = try? loaded(id), let path = queue.record.checkout, FileManager.default.fileExists(atPath: path) else { return nil }
        return (path, queue.runner != nil)
    }

    private func removeCheckout(of id: ProjectID, _ removal: MergeQueueCheckouts.Removal) async -> Bool {
        guard let queue = try? loaded(id) else { return false }
        if case .withProject = removal {
            queues[id]?.isRemoving = true
            if let current = queue.current {
                if case .entry(let entryID) = current.job, entry(entryID, in: id)?.state == .pushing {} else { current.task.cancel() }
            }
            await waitUntilIdle(id)
            while let maintenance = queues[id]?.maintenance { _ = await maintenance.value }
        }
        guard let project = await manager.store.project(id) else { return false }
        if case .withProject = removal { queues[id]?.repository = URL(fileURLWithPath: project.path, isDirectory: true) }
        // Read after every wait: a run may have started, or another removal.
        guard let queue = queues[id], queue.runner == nil, queue.maintenance == nil, let path = queue.record.checkout else { return false }
        if case .ifUnused = removal, let used = queue.record.checkoutUsedAt, now().timeIntervalSince(used) < Self.idleLimit { return false }
        let task = Task { await self.trashCheckout(path, project) }
        queues[id]?.maintenance = task
        return await task.value
    }

    private func trashCheckout(_ path: String, _ project: Project) async -> Bool {
        let removed = await manager.removeQueueCheckout(URL(fileURLWithPath: path, isDirectory: true), project: project)
        if removed {
            retiredCheckouts.insert(path)
            try? change(project.id) { record, _ in record.checkout = nil }
        }
        queues[project.id]?.maintenance = nil
        kick(project.id)
        return removed
    }

    private func projectRemoval(of id: ProjectID, committed: Bool) async {
        guard committed else {
            queues[id]?.isRemoving = false
            kick(id)
            return
        }
        let queue = queues.removeValue(forKey: id)
        if let repository = queue?.repository {
            for entry in queue?.entries ?? [] where entry.state.isLive || entry.unsettled { await release(entry, repository: repository) }
        }
        let folder = folder(id)
        await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: folder) }
    }
}
