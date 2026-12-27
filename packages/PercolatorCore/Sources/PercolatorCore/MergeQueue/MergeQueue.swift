import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// What the merge queue asks of the rest of the daemon.
struct MergeQueueHost: Sendable {
    /// Tests of the engine alone: the approval, whatever is stored. Never set by the daemon (`DaemonMergeQueueTests`).
    var approvalOverride: (@Sendable (ProjectID) async -> MergeQueueApproval?)?
    /// The project's landing settings with the target branch's files; nil: the project is gone.
    var settings: @Sendable (ProjectID, [LandingFile]) async -> LandingSettings? = { _, _ in nil }
    /// Hands a returned entry to its session.
    var returned: @Sendable (MergeQueueEntry) async -> MergeQueueDelivery = { _ in .later }
    /// After a landing, the session's checkout already moved: its outcome, its parent. Repeats only when a crash cut it short.
    var landed: @Sendable (MergeQueueEntry) async -> Void = { _ in }
    /// An entry that `holdsNews` is no longer awaited (`MergeQueueEntry.isAwaited`): its submitting turn is news now.
    var ended: @Sendable (MergeQueueEntry) async -> Void = { _ in }
    /// Says in the session's transcript that its work landed.
    var announced: @Sendable (MergeQueueEntry) async -> Void = { _ in }
    /// Archive When Landed, asked for: why it was skipped; nil once archived.
    var archive: @Sendable (MergeQueueEntry) async -> String? = { _ in nil }
    /// Shows `notice` in the session's transcript.
    var notice: @Sendable (MergeQueueEntry, String) async -> Void = { _, _ in }
    /// The queue paused itself; the session it concerns most.
    var paused: @Sendable (ProjectID, MergeQueuePause, SessionID?) async -> Void = { _, _, _ in }
    /// The person said on the card how the project's work lands: stored as their own setting.
    var choseMethod: @Sendable (ProjectID, LandingMethod) async throws -> Void = { _, _ in }
    /// The person has a new request to answer.
    var consentRequested: @Sendable (ProjectID, MergeQueueConsentRequest) async -> Void = { _, _ in }
    /// A returned entry's session can't take it (once per entry).
    var undeliverable: @Sendable (MergeQueueEntry) async -> Void = { _ in }
    /// The project's queue starts or stops working (keeps the Mac awake).
    var working: @Sendable (ProjectID, Bool) async -> Void = { _, _ in }
    /// Puts the builds of a checkout first for some minutes.
    var prioritize: @Sendable (_ checkout: String, _ minutes: Int) async -> Void = { _, _ in }
    /// Whether a build of the checkout is queued or running.
    /// A build in `checkout`, but not in one of `others` inside it.
    var isBuilding: @Sendable (_ checkout: String, _ others: [String]) async -> Bool = { _, _ in false }
    /// The builds of a checkout queued since a date, for the step they belong to; nil when they can't be read.
    var builds: @Sendable (_ checkout: String, LandingSummary.Step.Kind, _ since: Date) async -> [LandingSummary.Build]? = { _, _, _ in nil }
    /// The same, each time they change.
    var buildChanges: @Sendable (_ checkout: String, LandingSummary.Step.Kind, _ since: Date) async -> AsyncStream<[LandingSummary.Build]> = { _, _, _ in
        AsyncStream { $0.finish() }
    }
}

extension MergeQueueHost {
    /// The daemon's own services behind the queue.
    mutating func connect(slots: SlotMonitor, keepAwake: KeepAwake?) {
        working = { [weak keepAwake] in await keepAwake?.setLanding($0, $1) }
        prioritize = { [weak slots] in await slots?.prioritize(checkout: $0, minutes: $1) }
        isBuilding = { [weak slots] in await slots?.hasBuild(in: $0, except: $1) ?? false }
        builds = { [weak slots] in await slots?.landingBuilds(in: $0, step: $1, since: $2) }
        buildChanges = { [weak slots] in slots?.landingBuildChanges(in: $0, step: $1, since: $2) ?? AsyncStream { $0.finish() } }
    }

    /// The session side (`SessionManager+MergeQueueEvents`) and the person's notifications.
    mutating func connect(manager: SessionManager, notifier: HostNotifier) {
        settings = { [weak manager] in await manager?.landingSettings($0, files: $1) }
        choseMethod = { [weak manager] in
            _ = try await manager?.updateProjectSetting(UpdateProjectSettingParams(projectID: $0, key: .landingMethod, user: .set(.string($1.rawValue))))
        }
        returned = { [weak manager] in await manager?.takeReturned($0) ?? .later }
        landed = { [weak manager] in await manager?.noteLanded($0) }
        ended = { [weak manager] in 
            guard let agent = $0.agentID else { return }
            await manager?.agents.releaseLandingNews(of: agent, in: $0.sessionID)
        }
        announced = { [weak manager] in await manager?.announceLanded($0) }
        archive = { [weak manager] in await manager?.archiveLanded($0) }
        notice = { [weak manager] in await manager?.noteMergeQueue($1, for: $0) }
        paused = { [weak notifier] _, pause, session in
            guard let session else { return }
            await notifier?.mergeQueueNotification(.mergeQueuePaused, session: session, body: MergeQueueText.line(pause.message, limit: 200))
        }
        consentRequested = { [weak notifier] _, request in
            await notifier?.mergeQueueNotification(
                .mergeQueueConsent, session: request.sessionID,
                body: request.asksMethod == true ? "Choose how work lands in this project" : MergeQueueText.line("Land on \(request.destination.branch)" + (request.verify.map { ", checked with \($0)" } ?? ", without checks"), limit: 200))
        }
        undeliverable = { [weak notifier] entry in
            await notifier?.mergeQueueNotification(
                .mergeQueueReturned, session: entry.sessionID, body: MergeQueueText.line(entry.failure?.message ?? "", limit: 200))
        }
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
    static let keptLogs = 100
    /// Most of each log once its landing ended.
    static let maxKeptLogBytes: Int64 = 1024 * 1024
    /// Longest wait for how a step's builds ended.
    static let lastBuildsTimeout = Duration.seconds(5)

    enum Job: Equatable {
        case entry(String)
        /// The target branch alone, after two sessions failed in a row.
        case target
        /// `mergeQueue.landed` of a landed entry.
        case landed(String)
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
    /// The project folders beside their target branches (`+Folder`).
    var folders: [ProjectID: Folder] = [:]
    private(set) var isStarted = false
    private(set) var isStopping = false
    /// Everything ended: the store belongs to the next daemon.
    private(set) var isClosed = false
    /// Projects a publish is under way for, and those that changed meanwhile.
    var publishing: Set<ProjectID> = []
    var republish: Set<ProjectID> = []
    /// Entries a submission stored but hasn't confirmed: not run yet.
    private var admitting: Set<String> = []
    private var delivering: Set<ProjectID> = []
    /// Asked for while one was under way, which may have passed the entry already.
    private var redeliver: Set<ProjectID> = []
    /// Worktree paths removed this run: their cleanup deletes build leftovers by path, so none is used again.
    var retiredCheckouts: Set<String> = []
    /// The config files of the target commit read last: a commit's never change.
    var landingFiles: [ProjectID: (commit: String, files: [LandingFile])] = [:]
    /// The entry whose agent commits the way just chosen, while the answer is being stored (ADR 0065).
    var sharing: [ProjectID: MergeQueueEntry.ID] = [:]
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

    /// Reads every project's queue and shows it to the clients. Before serving; nothing runs until `start`.
    func restore() async {
        for project in await manager.store.projects where project.isGitRepository {
            guard let queue = try? loaded(project.id), queue.isUsed else { continue }
            // Also with a publish on its way: the first Welcome has it.
            publishing.insert(project.id)
            await publishNow(project.id)
        }
    }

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
            await tellNews(project.id)
            await refreshConsent(project.id)
            kick(project.id)
            checkFolder(project.id)
        }
    }

    /// Ends what runs: a command is killed, a started push goes on by itself and the next start waits for it.
    func stop() async {
        isStopping = true
        for queue in queues.values { queue.current?.task.cancel() }
        for id in folders.keys { cancelFolder(id) }
        for queue in queues.values { await queue.runner?.value }
        for id in Array(folders.keys) { await waitForFolder(id) }
        isClosed = true
    }

    /// Returns once the project's queue has nothing it can do now.
    func waitUntilIdle(_ id: ProjectID) async {
        while let runner = queues[id]?.runner { await runner.value }
    }

    /// For `SessionManager.setMergeQueue`.
    nonisolated var link: MergeQueueLink {
        MergeQueueLink(
            checkout: { [weak self] in await self?.checkout(of: $0) },
            remove: { [weak self] in await self?.removeCheckout(of: $0, $1) ?? false },
            removeCache: { [weak self] in await self?.removeCache(of: $0, onlyUnused: $1) ?? false },
            projectRemoval: { [weak self] in await self?.projectRemoval(of: $0, committed: $1) },
            hold: { [weak self] in await self?.hold($0, in: $1) ?? .none },
            news: LandingNews(
                isHeld: { [weak self] in await self?.isNewsHeld(of: $0, in: $1) ?? false },
                hold: { [weak self] in await self?.holdNews(of: $0, in: $1) ?? false },
                drop: { [weak self] in await self?.dropNews(of: $0, in: $1) }),
            withdraw: { [weak self] in await self?.withdraw($0, in: $1) ?? true },
            count: { [weak self] in await self?.count($0) ?? 0 },
            configChanged: { [weak self] in await self?.configChanged($0) },
            carryOver: { [weak self] in await self?.carryOver($0, $1) },
            deliver: { [weak self] in await self?.deliver($0) },
            movedOn: { [weak self] in await self?.noteMovedOn($1, agent: $2, in: $0) },
            notTaken: { [weak self] in await self?.notTaken($1, in: $0) })
    }

    /// Whether work of the session is in the queue: it can't be archived then.
    private func hold(_ session: SessionID, in id: ProjectID) -> MergeQueueLink.Hold {
        // A queue that can't be read is off: it never lands, so it holds nobody.
        let mine = (try? loaded(id))?.entries.filter { $0.sessionID == session && $0.state.isLive } ?? []
        return mine.contains { $0.state == .pushing } ? .pushing : mine.isEmpty ? .none : .waiting
    }

    // MARK: News

    private func isNewsHeld(of agent: AgentID, in session: Session) -> Bool {
        (try? loaded(session.projectID))?.entries.contains { $0.holdsNews == true && $0.sessionID == session.id && $0.agentID == agent } ?? false
    }

    /// Marks the agent's newest awaited entry to tell its turn's end; false without one, when that can't be stored, or in a
    /// queue a problem has paused: nothing lands until the person looks, and only the pause's own session was told.
    private func holdNews(of agent: AgentID, in session: Session) -> Bool {
        let id = session.projectID
        guard !isClosed, let queue = try? loaded(id), queue.record.pause.map({ $0.reason == .person }) ?? true, let entry = queue.entries
            .filter({ $0.sessionID == session.id && $0.agentID == agent && $0.isAwaited }).max(by: { $0.submittedAt < $1.submittedAt }) else { return false }
        do {
            try change(id) { _, entries in
                if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].holdsNews = true }
            }
            return true
        } catch {
            return false
        }
    }

    private func dropNews(of agent: AgentID?, in session: Session) {
        let isIt = { (entry: MergeQueueEntry) -> Bool in
            entry.holdsNews == true && entry.sessionID == session.id && (agent == nil || entry.agentID == agent)
        }
        guard !isClosed, (try? loaded(session.projectID))?.entries.contains(where: isIt) == true else { return }
        try? change(session.projectID) { _, entries in
            for index in entries.indices where isIt(entries[index]) { entries[index].holdsNews = nil }
        }
    }

    /// Tells the news of entries no longer awaited, once each. What a stop leaves, the next `start` tells.
    private func tellNews(_ id: ProjectID) async {
        let ended = (queues[id]?.entries ?? []).filter { $0.holdsNews == true && !$0.isAwaited }
        guard !ended.isEmpty, !isStopping else { return }
        let ids = Set(ended.map(\.id))
        do {
            try change(id) { _, entries in
                for index in entries.indices where ids.contains(entries[index].id) { entries[index].holdsNews = nil }
            }
        } catch {
            Self.logger.error("Couldn't store that a landing was told: \(String(describing: error), privacy: .public)")
        }
        for entry in ended { await host.ended(entry) }
    }

    /// Takes everything of the session out; false when its push has started.
    private func withdraw(_ session: SessionID, in id: ProjectID) async -> Bool {
        for entry in (try? loaded(id))?.entries ?? [] where entry.sessionID == session && entry.state.isLive {
            guard entry.state != .pushing else { return false }
            // For an archive: no news of a session on its way out.
            if entry.holdsNews == true {
                try? change(id) { _, entries in
                    if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].holdsNews = nil }
                }
            }
            guard (try? await remove(entry.id, in: id)) == true else { return false }
        }
        return true
    }

    private func count(_ id: ProjectID) -> Int { (try? loaded(id))?.entries.count(where: \.state.isLive) ?? 0 }

    // MARK: Requests

    /// The project's queue: its pause and every entry kept, waiting ones in landing order after the running one.
    func snapshot(_ id: ProjectID) throws -> (record: MergeQueueRecord, entries: [MergeQueueEntry]) {
        let queue = try loaded(id)
        let (live, past) = Self.ordered(queue.entries)
        return (queue.record, live + past)
    }

    /// Queues the session's `HEAD`. A session has one entry: submitting again replaces it in its place (a running one stops
    /// and the new commit goes next); after a return it goes next, `maxReturns` times in a row, then to the back. A push
    /// already started can't be replaced: the new commit queues behind. What the person's approval doesn't cover is held back
    /// until they answer (`MergeQueue+Consent`).
    func submit(_ submission: MergeQueueSubmission) async throws -> MergeQueueEntry {
        guard let session = await manager.store.session(submission.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(submission.sessionID)")
        }
        let proposed = try Self.command(submission.verify)
        guard let known = await manager.store.project(session.projectID), known.isGitRepository else {
            throw ProtocolError(code: .invalidRequest, message: "The merge queue needs a git project")
        }
        // Before the remote is asked anything: other ways to land need no target.
        try Self.requireQueue(await landing(of: known.id))
        let target = try await submissionTarget(known)
        let (project, commit) = try await manager.submittable(submission.sessionID, target: target)
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        guard try await isApproved(target, repository: repository) else {
            throw ProtocolError(code: .invalidRequest, message: "\(target.remote) no longer points where it did")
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
            state: .waiting, submittedAt: now(), target: target, proposed: proposed)
        // Unreadable: known to be verified with nothing.
        let approval = (try? await approval(project.id)) ?? nil
        if submission.verified { entry.verifiedCommand = proposed ?? approval?.verify }
        let settings = await settings(project.id, including: target)
        try Self.requireQueue(settings[target])
        admitting.insert(entry.id)
        defer {
            admitting.remove(entry.id)
            kick(project.id)
        }
        do {
            try await worktrees.keepSubmitted(commit, entry: entry.id, repository: repository)
        } catch {
            throw ProtocolError(code: .gitFailed, message: "Couldn't keep the submitted commit: \(error)")
        }
        let replaced: MergeQueueEntry?
        do {
            (entry, replaced) = try insert(entry, settings)
        } catch {
            await release(entry, repository: repository)
            throw error
        }
        if let agent = entry.agentID { await manager.agents.noteSubmitted(agent) }
        if let replaced { await release(replaced, repository: repository) }
        // An archive marks its session before it asks the queue, this asks after the entry is in: one of the two sees the other.
        if await manager.isLeaving(submission.sessionID) {
            _ = try await remove(entry.id, in: project.id)
            throw ProtocolError(code: .invalidRequest, message: "The session is being archived")
        }
        await refreshConsent(project.id)
        return self.entry(entry.id, in: project.id) ?? entry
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
        cancelCurrentRun(id)
    }

    func resume(_ id: ProjectID) async throws {
        // Paused because the remote or its default branch changed: what waits is then submitted for the new one, which the
        // person is asked about instead of the same pause again.
        var target: MergeQueueTarget?
        if host.approvalOverride == nil, try loaded(id).record.pause?.reason == .settings, let project = await manager.store.project(id) {
            target = try? await resolveTarget(project)
        }
        try change(id) { record, entries in
            record.pause = nil
            for index in entries.indices where entries[index].state.isLive {
                entries[index].pushes = 0
                if let target, entries[index].state == .waiting { entries[index].target = target }
            }
        }
        await refreshConsent(id)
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
                guard let entry = self.entry(entry.id, in: id), entry.undelivered else { continue }
                await deliver(entry, in: id)
            }
        } while redeliver.contains(id)
    }

    private func deliver(_ entry: MergeQueueEntry, in id: ProjectID) async {
        let result = await host.returned(entry)
        if result == .later { return }
        var isNews = false
        try? change(id) { _, entries in
            guard let index = entries.firstIndex(where: { $0.id == entry.id }), entries[index].undelivered else { return }
            switch result {
            case .taken:
                entries[index].undelivered = false
                entries[index].undeliverable = nil
            case .impossible(let isGone):
                // Archived since: nobody waits for it.
                isNews = !isGone && entries[index].undeliverable != true
                entries[index].undeliverable = true
                if isGone { entries[index].undelivered = false }
            case .later: break
            }
        }
        if isNews { await host.undeliverable(entry) }
    }

    /// Sessions of the project (nil: every one) can take a turn again.
    private func deliver(_ id: ProjectID?) async {
        for id in id.map({ [$0] }) ?? Array(queues.keys) where queues[id]?.entries.contains(where: \.undelivered) == true {
            await deliverReturned(id)
        }
    }

    private func noteMovedOn(_ session: SessionID, agent: AgentID, in id: ProjectID) {
        let isIt = { (entry: MergeQueueEntry) -> Bool in
            entry.sessionID == session && (entry.agentID ?? agent) == agent && entry.movedOn != true && (entry.state.isLive || entry.unsettled)
        }
        guard (try? loaded(id))?.entries.contains(where: isIt) == true else { return }
        try? change(id) { _, entries in
            for index in entries.indices where isIt(entries[index]) { entries[index].movedOn = true }
        }
    }

    /// The turn that told a session of its returned entry never got through (a usage limit): told again later.
    private func notTaken(_ entryID: String, in id: ProjectID) {
        try? change(id) { _, entries in
            guard let index = entries.firstIndex(where: { $0.id == entryID }), entries[index].state == .returned else { return }
            let entry = entries[index]
            guard !entries.contains(where: { $0.sessionID == entry.sessionID && $0.submittedAt > entry.submittedAt }) else { return }
            entries[index].undelivered = true
        }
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
        publish(id)
        // Replaced by another agent's submission: gone with its mark.
        let replaced = before.entries.filter { $0.holdsNews == true && deleted.contains($0.id) }
        if !replaced.isEmpty { Task { [host] in for entry in replaced { await host.ended(entry) } } }
        if entries.contains(where: { $0.holdsNews == true && !$0.isAwaited }) { Task { [weak self] in await self?.tellNews(id) } }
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
    private func insert(_ new: MergeQueueEntry, _ settings: SettingsByTarget) throws -> (MergeQueueEntry, replaced: MergeQueueEntry?) {
        let id = new.projectID
        let queue = try loaded(id)
        guard !isStopping else { throw ProtocolError(code: .invalidRequest, message: "Percolator is stopping: submit again once it is back") }
        guard !queue.isRemoving else { throw ProtocolError(code: .invalidRequest, message: "The project is being removed") }
        let mine = queue.entries.filter { $0.sessionID == new.sessionID }
        let replaced = mine.first { $0.state.isLive && $0.state != .pushing }
        let positions = queue.entries.filter(\.state.isLive).map(\.position)
        let next = (positions.min() ?? 0) - 1, last = (positions.max() ?? 0) + 1
        var entry = new
        if let replaced {
            entry.position = replaced.state == .waiting ? replaced.position : next
            entry.returns = replaced.returns
            entry.archives = replaced.archives
        } else {
            entry.position = last
            let latest = mine.max { $0.submittedAt < $1.submittedAt }
            if let latest, latest.state == .returned {
                entry.archives = latest.archives
                if latest.returns < Self.maxReturns {
                    entry.position = next
                    entry.returns = latest.returns + 1
                }
            }
        }
        if host.approvalOverride == nil { entry.hold(queue.record.consent, settings) }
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

    /// Ends the run under way, unless it is past stopping: a started push, or what follows a landing.
    func cancelCurrentRun(_ id: ProjectID) {
        guard let current = queues[id]?.current else { return }
        switch current.job {
        case .entry(let entryID) where entry(entryID, in: id)?.state == .pushing: return
        case .landed: return
        case .entry, .target: current.task.cancel()
        }
    }

    private func setPause(_ id: ProjectID, _ pause: MergeQueuePause) throws {
        try change(id) { record, entries in
            record.pause = pause
            Self.takeBack(&entries)
        }
    }

    /// A run cut short before its push waits again, ahead of everything submitted meanwhile.
    static func takeBack(_ entries: inout [MergeQueueEntry]) {
        let first = entries.filter(\.state.isLive).map(\.position).min() ?? 0
        for index in entries.indices where entries[index].state.isRunning && entries[index].state != .pushing {
            entries[index].state = .waiting
            entries[index].position = first - 1
        }
    }

    /// Pauses for `halt`; a pause that can't be stored still holds until the daemon ends.
    func pause(_ id: ProjectID, for halt: Halt) async {
        let pause = MergeQueuePause(reason: halt.reason, message: halt.message, output: halt.output, at: now())
        Self.logger.notice("Merge queue of \(id, privacy: .public) paused: \(halt.message, privacy: .public)")
        do {
            try setPause(id, pause)
        } catch {
            Self.logger.error("Couldn't store the pause: \(String(describing: error), privacy: .public)")
            queues[id]?.record.pause = pause
        }
        let (live, past) = Self.ordered(queues[id]?.entries ?? [])
        publish(id)
        await host.paused(id, pause, (live.first ?? past.first)?.sessionID)
    }

    // MARK: Runner

    func kick(_ id: ProjectID) {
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
        guard let next = queue.entries.filter({ $0.state == .waiting && $0.awaitsConsent != true }).min(by: { $0.position < $1.position }),
              // Its turn, not the next one's: `submit` starts the queue again once it is confirmed.
              !admitting.contains(next.id) else { return nil }
        return .entry(next.id)
    }

    private func work(_ id: ProjectID) async {
        await host.working(id, true)
        await settleLanded(id)
        await deliverReturned(id)
        await refreshConsent(id)
        while let job = nextJob(id) {
            let task = Task { await self.run(job, in: id) }
            queues[id]?.current = (job, task)
            await task.value
            queues[id]?.current = nil
            await settleLanded(id)
            await deliverReturned(id)
            await prune(id)
            await refreshConsent(id)
        }
        // What the last look sent back because the project's work lands another way now.
        await deliverReturned(id)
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
            // `settleLanded` runs it itself.
            case .landed: break
            }
        } catch {
            // Cancelled: whoever did it set the state.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            await pause(id, for: error as? Halt ?? Halt(reason: .internalFailure, message: String(describing: error)))
        }
    }

    /// What follows a landing (ADR 0061), each step once also over restarts: the session's checkout moves, its outcome is
    /// set and a parent told, `mergeQueue.landed` runs, and the session is archived if the person chose that.
    private func settleLanded(_ id: ProjectID) async {
        for entry in queues[id]?.entries ?? [] where entry.unsettled {
            await hook?(.beforeSettle, entry)
            guard !isStopping else { return }
            // On its own: neither what follows nor the next landing waits for it. A restart looks at every folder anyway.
            checkFolder(id)
            if entry.reported != true {
                var settled = entry
                let move = await manager.moveSessionToLanded(entry.sessionID, submitted: entry.commit, landed: entry.head ?? entry.commit)
                if case .kept(let reason) = move {
                    Self.logger.notice("\(entry.sessionID, privacy: .public) stays where it is after landing: \(reason, privacy: .public)")
                }
                settled.movedCheckout = move == .moved
                settled.movedOn = self.entry(entry.id, in: id)?.movedOn
                await host.landed(settled)
                settle(entry.id, in: id) {
                    $0.movedCheckout = settled.movedCheckout
                    $0.reported = true
                }
            }
            if entry.announced != true {
                // Marked first: a restart in between loses the row and never says it twice.
                settle(entry.id, in: id) { $0.announced = true }
                if self.entry(entry.id, in: id)?.announced == true { await host.announced(entry) }
            }
            if entry.ranLanded != true {
                guard case .ended(let problem, let isSkipped) = await runLanded(entry, in: id) else { return }
                settle(entry.id, in: id) {
                    $0.ranLanded = true
                    $0.skippedLanded = isSkipped ? true : nil
                    $0.notice = problem
                }
            }
            guard let landed = self.entry(entry.id, in: id), !isStopping, !isRemoving(id) else { return }
            var problems = [landed.notice].compactMap(\.self)
            if landed.archives == true {
                let skipped = landed.notice == nil || landed.skippedLanded == true ? await host.archive(landed) : "The After Landing command failed"
                if let skipped { problems.append("Not archived: \(skipped)") }
            }
            let notice = problems.isEmpty ? nil : MergeQueueText.line(problems.joined(separator: ". "))
            settle(entry.id, in: id) {
                $0.notice = notice
                $0.unsettled = false
            }
            if let notice { await host.notice(landed, notice) }
            await releaseEntry(entry)
        }
    }

    private func settle(_ entryID: String, in id: ProjectID, _ body: (inout MergeQueueEntry) -> Void) {
        do {
            try change(id) { _, entries in
                if let index = entries.firstIndex(where: { $0.id == entryID }) { body(&entries[index]) }
            }
        } catch {
            Self.logger.error("Couldn't store what followed the landing of \(entryID, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private enum LandedEnd: Sendable {
        /// The daemon stops or the project goes: run again at the next start.
        case interrupted
        case ended(problem: String?, isSkipped: Bool = false)
    }

    private func runLanded(_ entry: MergeQueueEntry, in id: ProjectID) async -> LandedEnd {
        // The landed commit's: one it took out has no script to run any more, one it changed nobody approved yet.
        let command: String
        do {
            guard let target = entry.target, let landed = try await settings(id, target, at: entry.head ?? entry.commit)?.landed else {
                return .ended(problem: nil)
            }
            guard !landed.isShared || queues[id]?.record.consent?.allows(landed: landed) == true else {
                return .ended(problem: "The After Landing command is new or changed, so it didn't run: it needs your approval first", isSkipped: true)
            }
            command = landed.text
        } catch {
            return isStopping ? .interrupted : .ended(problem: "The After Landing command couldn't be read: \(MergeQueueText.line(String(describing: error)))")
        }
        guard let project = await manager.store.project(id), !isStopping, !isRemoving(id) else { return .interrupted }
        let run = Task { try await self.runLanded(command, entry, project) }
        queues[id]?.current = (.landed(entry.id), Task {
            await withTaskCancellationHandler { _ = await run.result } onCancel: { run.cancel() }
        })
        defer { queues[id]?.current = nil }
        do {
            return .ended(problem: try await run.value)
        } catch is CancellationError {
            return .interrupted
        } catch {
            let reason = (error as? Halt)?.message ?? String(describing: error)
            return .ended(problem: "The After Landing command couldn't run: \(MergeQueueText.line(reason))")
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
        return names.filter(isCheckoutName).sorted().map { folder.appending(path: $0).path }
    }

    /// Every landing kept that ever ran (#1609).
    func landingSpans() -> [MergeQueueLandingSpan] {
        queues.flatMap { id, queue in
            queue.entries.compactMap { entry in
                entry.startedAt.map { MergeQueueLandingSpan(projectID: id, sessionID: entry.sessionID, start: $0, end: entry.finishedAt) }
            }
        }
    }

    /// The `number`th folder name for the queue's worktree; `ptr-` like the pool's slots, so it reads as Percolator's anywhere.
    static func checkoutName(_ number: Int) -> String { number == 1 ? "ptr-queue" : "ptr-queue-\(number)" }

    /// `queue`, `queue-2`…: made before the `ptr-` names, kept until replaced.
    private static func isCheckoutName(_ name: String) -> Bool {
        ["ptr-queue", "queue"].contains { name == $0 || name.hasPrefix("\($0)-") }
    }

    /// Whether a canonical path is (or was, before its removal) one of a project's worktrees under `root`. Blocking.
    static func isCheckout(_ path: String, in root: URL, of id: ProjectID) -> Bool {
        let url = URL(fileURLWithPath: path)
        return isCheckoutName(url.lastPathComponent) && url.deletingLastPathComponent().path == folder(id, in: root).canonicalized.path
    }

    /// Setup, verify and push logs of one entry (`target` for a check of the target branch).
    nonisolated static let targetLogs = "target"
    func logs(_ name: String, in id: ProjectID) -> URL {
        folder(id).appending(path: "logs/\(name)", directoryHint: .isDirectory)
    }

    /// Keeps the newest `keptEntries` entries that left the queue, `keptLogs` of them with the end of their logs.
    private func prune(_ id: ProjectID) async {
        let past = (queues[id]?.entries ?? []).filter { !$0.state.isLive && !$0.undelivered && !$0.unsettled }
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        let logs = past.dropFirst(Self.keptLogs).map { self.logs($0.id, in: id) }
        let kept = past.prefix(Self.keptLogs).map { self.logs($0.id, in: id) } + [self.logs(Self.targetLogs, in: id)]
        await BlockingIO.runToCompletion {
            for folder in logs { try? FileManager.default.removeItem(at: folder) }
            for folder in kept { for name in Self.logNames { QueueProcess.cut(folder.appending(path: "\(name).log"), to: Self.maxKeptLogBytes) } }
        }
        let old = Set(past.dropFirst(Self.keptEntries).map(\.id))
        if !old.isEmpty { try? change(id) { _, entries in entries.removeAll { old.contains($0.id) } } }
    }

    // MARK: Worktree

    func isRemoving(_ id: ProjectID) -> Bool { queues[id]?.isRemoving == true }

    private func checkout(of id: ProjectID) -> (path: String, isWorking: Bool)? {
        guard let queue = try? loaded(id), let path = queue.record.checkout, FileManager.default.fileExists(atPath: path) else { return nil }
        return (path, queue.runner != nil)
    }

    private func removeCheckout(of id: ProjectID, _ removal: MergeQueueLink.Removal) async -> Bool {
        guard let queue = try? loaded(id) else { return false }
        if case .withProject = removal {
            queues[id]?.isRemoving = true
            if let current = queue.current {
                if case .entry(let entryID) = current.job, entry(entryID, in: id)?.state == .pushing {} else { current.task.cancel() }
            }
            cancelFolder(id)
            await waitUntilIdle(id)
            await waitForFolder(id)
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

    /// Deletes the verify command's folder of an idle queue (`cache`), all of it: a command's own files belong together.
    private func removeCache(of id: ProjectID, onlyUnused: Bool) async -> Bool {
        guard let queue = try? loaded(id), queue.runner == nil, queue.maintenance == nil, !queue.isRemoving else { return false }
        if onlyUnused, let used = queue.record.checkoutUsedAt, now().timeIntervalSince(used) < Self.idleLimit { return false }
        // No run starts meanwhile.
        let task = Task { () -> Bool in
            let removed = await self.deleteCache(id)
            self.queues[id]?.maintenance = nil
            self.kick(id)
            return removed
        }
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
            checkFolder(id)
            return
        }
        let queue = queues.removeValue(forKey: id)
        landingFiles[id] = nil
        folders[id] = nil
        if let repository = queue?.repository {
            for entry in queue?.entries ?? [] where entry.state.isLive || entry.unsettled { await release(entry, repository: repository) }
        }
        let folder = folder(id)
        await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: folder) }
    }
}
