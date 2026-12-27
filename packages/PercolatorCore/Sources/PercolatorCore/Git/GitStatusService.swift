import Foundation
import Synchronization
import os
import PercolatorProtocol

/// Whether the daemon executable runs `GitStatusService`. Always on in Release; a DEBUG daemon turns it off with
/// `PERCOLATOR_GIT_STATUS=0`, so UI-test daemons that don't show git summaries watch nothing (any other value, or none,
/// keeps it on). The variable is ignored in Release.
public enum GitStatusSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_GIT_STATUS"] != "0"
    }
}

/// Keeps `Session.git` (branch, +/−, ahead/behind, dirty files) current for every live session: one watcher per session
/// workspace, a debounced recompute after changes, polling when the watcher can't start. Publishes through
/// `StateStore.setGit` only when the summary changed; the value is derived and never persisted. Sessions a client shows
/// (`SessionVisibility`) or a Diff tab follows refresh at the debounce; the rest at most once per `unviewedInterval`
/// (#728). A session `DiffService` watches takes +/− from its summary (`DiffSummaries`) instead of a diff of its own.
actor GitStatusService {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "git-status")

    private final class Watch {
        var handle: (any FileWatchHandle)?
        /// Drops batches that only touch ignored paths (build output, #645).
        var filter: IgnoreFilter?
        var debounce: Task<Void, Never>?
        var poll: Task<Void, Never>?
        /// The first refresh after the watch started.
        var initial: Task<Void, Never>?
        var refreshing = false
        var dirty = false
        /// Runs in a row that published nothing while changes kept coming (#645).
        var unchanged = 0
        /// Tells the scheduled task in `debounce` from one that replaced it (#728: becoming viewed reschedules).
        var scheduled = UUID()
        /// The gate lane its git follows, flipped when the session becomes (un)viewed, also while commands wait.
        let lane = GitGate.LaneRef(.background)

        func cancel() {
            debounce?.cancel()
            poll?.cancel()
            initial?.cancel()
            handle?.stop()
        }
    }

    private let store: StateStore
    private let hub: EventHub
    private let computer: DiffComputer
    private let watching: any FileWatching
    private let debounce: Duration
    /// Longest wait between reruns while changes keep coming but refreshes keep finding nothing new (#645).
    private let maxBackoff: Duration
    private let pollInterval: Duration
    /// Times the debounce and the poll (tests inject a `ManualClock`).
    private let clock: any Clock<Duration>
    private let configs: ProjectConfigs?
    private var watches: [SessionID: Watch] = [:]
    private var consumer: Task<Void, Never>?
    private var stopped = false
    /// Per session: the newest computation started and the newest one applied, so a slow older run never overwrites a newer one.
    private var started: [SessionID: UInt64] = [:]
    private var applied: [SessionID: UInt64] = [:]
    /// Watcher batches dropped as ignored-only (for tests).
    private var dropped = 0
    /// Longest wait before a refresh of a session nobody shows; nil: every session counts as shown.
    private let unviewedInterval: Duration?
    private let visibility: SessionVisibility?
    private let diffs: DiffSummaries?
    /// The union of the sessions clients show, as last read from `visibility`.
    private var visible: Set<SessionID> = []
    /// Sessions whose Diff watch counted as viewed when last seen (to spot one becoming viewed).
    private var diffViewed: Set<SessionID> = []
    /// The base ref each session's last refresh diffed against: a Diff watch's +/− count only on the same base.
    private var baseRefs: [SessionID: String] = [:]
    private var followers: [Task<Void, Never>] = []

    /// `configs` supplies the configured base for a worktree that stored none (nil: `HEAD`), as `DiffService` uses it.
    init(
        store: StateStore, hub: EventHub, git: Git = Git(), watching: any FileWatching = FSEventsWatching(),
        debounce: Duration = .milliseconds(500), maxBackoff: Duration = .seconds(4), pollInterval: Duration = .seconds(30),
        maxConcurrent: Int = 2, configs: ProjectConfigs? = nil, clock: any Clock<Duration> = ContinuousClock(),
        unviewedInterval: Duration? = .seconds(30), visibility: SessionVisibility? = nil, diffs: DiffSummaries? = nil,
        gate: GitGate? = nil
    ) {
        self.store = store
        self.hub = hub
        self.unviewedInterval = unviewedInterval
        self.visibility = visibility
        self.diffs = diffs
        let gated = GatedRunner(base: git.runner, gate: gate ?? GitGate(limit: max(1, maxConcurrent)))
        self.computer = DiffComputer(git: Git(executable: git.executable, runner: gated, timeout: min(git.timeout, .seconds(30))))
        self.watching = watching
        self.debounce = debounce
        self.maxBackoff = max(debounce, maxBackoff)
        self.pollInterval = pollInterval
        self.clock = clock
        self.configs = configs
    }

    // MARK: Lifecycle

    /// Subscribes to session changes and watches every live session. Returns at once: the first scan runs detached.
    func start() {
        guard consumer == nil, !stopped else { return }
        let events = hub.subscribe()
        consumer = Task.detached { [weak self] in await self?.follow(events) }
        if let visibility {
            let updates = visibility.updates()
            followers.append(Task { [weak self] in
                for await shown in updates {
                    guard let self else { return }
                    await self.setVisible(shown)
                }
            })
        }
        if let diffs {
            let changes = diffs.changes()
            followers.append(Task { [weak self] in
                for await id in changes {
                    guard let self else { return }
                    await self.diffChanged(id)
                }
            })
        }
    }

    func stop() {
        stopped = true
        consumer?.cancel()
        consumer = nil
        for follower in followers { follower.cancel() }
        followers.removeAll()
        for watch in watches.values { watch.cancel() }
        watches.removeAll()
    }

    /// Stops the watches of sessions that are gone (a removed project's): their debounce, poll and refresh tasks end.
    /// A later upsert of one finds no project (`upserted` looks it up) and starts nothing.
    func forget(_ ids: [SessionID]) {
        for id in ids {
            watches.removeValue(forKey: id)?.cancel()
            started[id] = nil
            applied[id] = nil
            diffViewed.remove(id)
            baseRefs[id] = nil
        }
    }

    /// Number of sessions watched (for tests).
    func watchCount() -> Int { watches.count }

    /// Watcher batches dropped because they touched only ignored paths (for tests).
    func droppedCount() -> Int { dropped }

    /// Scans, then follows `.sessionUpserted`. A subscription the hub ended (overflow) is replaced and rescanned.
    private func follow(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled {
            await scan()
            for await event in events {
                if case let .sessionUpserted(session) = event.event { await upserted(session) }
            }
            guard !Task.isCancelled, !stopped else { return }
            events = hub.subscribe()
        }
    }

    private func scan() async {
        for session in await store.snapshot.sessions { await upserted(session) }
    }

    private static func isLive(_ status: SessionStatus) -> Bool {
        status != .archived && status != .missing
    }

    private func upserted(_ session: Session) async {
        guard !stopped else { return }
        let id = session.id
        if !Self.isLive(session.status) {
            if let watch = watches.removeValue(forKey: id) { watch.cancel() }
            if session.git != nil { _ = try? await store.setGit(id, nil) }
            return
        }
        // A session still being created may not have its worktree yet; its next upsert starts the watch.
        guard session.status != .creating, watches[id] == nil else { return }
        guard let project = await store.project(session.projectID) else { return }
        guard watches[id] == nil, !stopped, !isIdleWorkspace(session, of: project) else { return }
        let watch = Watch()
        watch.lane.set(lane(id))
        watches[id] = watch
        let workspace = session.workspace(in: project)
        let (gitDirs, sharedGitDirs) = await computer.externalGitDirs(of: workspace)
        guard watches[id] === watch else { return }
        // A change reported while the watch is being created is covered by the first refresh below: dropped here, not hopped
        // through a `Task` that the scheduler may run after that refresh finished (a needless second run, #337).
        let creating = Mutex(true)
        watch.filter = IgnoreFilter(root: workspace, git: computer.git)
        let handle = watching.watch(workspace, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] events in
            guard !creating.withLock({ $0 }) else { return }
            Task { await self?.changed(id, events) }
        }
        creating.withLock { $0 = false }
        watch.handle = handle
        if !handle.isWatching {
            Self.logger.notice("Polling git status of \(id, privacy: .public): its workspace can't be watched")
            let interval = pollInterval, clock = clock
            watch.poll = Task { [weak self] in
                while !Task.isCancelled {
                    try? await clock.sleep(for: interval)
                    guard !Task.isCancelled else { return }
                    await self?.changed(id)
                }
            }
        }
        // After the stream runs (it starts off this actor, #563), so no change falls between the first refresh and it.
        watch.initial = Task { [weak self] in
            await handle.started()
            await self?.refreshWatched(id)
        }
    }

    // MARK: Refresh

    /// A watcher batch: dropped when it only touches ignored paths, else marks the session changed.
    private func changed(_ id: SessionID, _ events: FileEvents) async {
        guard let watch = watches[id] else { return }
        if let filter = watch.filter {
            var relevant = filter.cachedVerdict(events)
            if relevant == nil { relevant = await GitGate.$laneRef.withValue(watch.lane, operation: { await filter.isRelevant(events) }) }
            guard relevant == true else {
                dropped += 1
                return
            }
            guard watches[id] === watch else { return }
        }
        changed(id)
    }

    private func changed(_ id: SessionID) {
        guard let watch = watches[id] else { return }
        watch.dirty = true
        guard !watch.refreshing, watch.debounce == nil else { return }
        schedule(id, watch, after: isViewed(id) ? debounce : unviewedInterval ?? debounce)
    }

    /// Runs the session's refresh after `delay` (nil: at once) in `watch.debounce`, which stays set until the run ends so
    /// `stop()` can cancel it and further changes only mark the watch dirty.
    private func schedule(_ id: SessionID, _ watch: Watch, after delay: Duration?) {
        let clock = clock, token = UUID()
        watch.scheduled = token
        watch.debounce = Task { [weak self] in
            if let delay { try? await clock.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.runScheduled(id, token)
        }
    }

    /// A scheduled run (cancelled with its watch, so the session's watch is still the one that scheduled it).
    private func runScheduled(_ id: SessionID, _ token: UUID) async {
        guard let watch = watches[id] else { return }
        await run(id, watch, scheduled: token)
    }

    /// The first refresh after the watch started: a still-sleeping debounce is cancelled, this run covers it.
    private func refreshWatched(_ id: SessionID) async {
        guard let watch = watches[id] else { return }
        if !watch.refreshing {
            watch.debounce?.cancel()
            watch.debounce = nil
        }
        await run(id, watch, scheduled: nil)
    }

    /// One refresh; changes that arrived during it schedule the next, never back to back: a viewed session waits one
    /// debounce, doubled per run in a row that published nothing, up to `maxBackoff` (#645); an unviewed one waits
    /// `unviewedInterval` (#728).
    /// `scheduled`: the token of the task in `watch.debounce` running it (nil: the first refresh).
    private func run(_ id: SessionID, _ watch: Watch, scheduled: UUID?) async {
        // Replaced (cancelled) between its wait and this hop: the task that replaced it runs instead.
        guard watches[id] === watch, !Task.isCancelled else { return }
        guard !watch.refreshing else {
            watch.dirty = true
            return
        }
        watch.refreshing = true
        watch.dirty = false
        let published = await refresh(id)
        watch.refreshing = false
        // Only this run's own task leaves `debounce` (one that replaced it, cancelling this one, stays).
        if let scheduled, watch.scheduled == scheduled { watch.debounce = nil }
        guard watches[id] === watch, !Task.isCancelled else { return }
        guard watch.dirty else {
            watch.unchanged = 0
            return
        }
        watch.unchanged = published ? 0 : watch.unchanged + 1
        guard watch.debounce == nil else { return }
        let wait = isViewed(id)
            ? Self.backoff(debounce: debounce, unchanged: watch.unchanged, max: maxBackoff)
            : unviewedInterval ?? debounce
        schedule(id, watch, after: wait)
    }

    // MARK: Viewed sessions (#728)

    /// Whether a client shows the session or a Diff tab follows it (always, without `unviewedInterval`).
    func isViewed(_ id: SessionID) -> Bool {
        unviewedInterval == nil || visible.contains(id) || diffs?.summary(id) != nil
    }

    private func lane(_ id: SessionID) -> GitGate.Lane {
        isViewed(id) ? .viewed : .background
    }

    /// The sessions clients show now. One that becomes shown while its refresh waits runs it at once.
    func setVisible(_ shown: Set<SessionID>) {
        let before = Set(watches.keys.filter(isViewed))
        let appeared = shown.subtracting(visible)
        visible = shown
        updateLanes()
        for id in watches.keys where !before.contains(id) && isViewed(id) { becameViewed(id) }
        let unwatched = appeared.filter { watches[$0] == nil }
        guard !unwatched.isEmpty else { return }
        // Not awaited: starting a watch runs git, and the next change of what is shown must not wait for it.
        Task { [weak self] in
            for id in unwatched { await self?.startShown(id) }
        }
    }

    private func startShown(_ id: SessionID) async {
        if let session = await store.session(id) { await upserted(session) }
    }

    /// A project's workspace nobody uses or shows (#1635): every project has one, so it is followed only once a client shows
    /// it or it holds an agent or a terminal. A watch once started stays.
    private func isIdleWorkspace(_ session: Session, of project: Project) -> Bool {
        project.isUnusedWorkspace(session) && !visible.contains(session.id)
    }

    /// Every watch's gate lane in line with whether its session is viewed (git already waiting moves with it).
    private func updateLanes() {
        for (id, watch) in watches { watch.lane.set(lane(id)) }
    }

    /// Starts from the plain debounce (backoff earned while unviewed doesn't carry over); a waiting run goes at once.
    private func becameViewed(_ id: SessionID) {
        guard let watch = watches[id] else { return }
        watch.unchanged = 0
        guard !watch.refreshing, let waiting = watch.debounce else { return }
        waiting.cancel()
        schedule(id, watch, after: nil)
    }

    /// The Diff watch's summary changed, appeared or went: its +/− go into `Session.git` without running git, and a
    /// session it makes viewed runs a waiting refresh at once.
    private func diffChanged(_ id: SessionID) async {
        if diffs?.summary(id) != nil {
            if diffViewed.insert(id).inserted, !visible.contains(id) { becameViewed(id) }
        } else {
            diffViewed.remove(id)
        }
        updateLanes()
        guard !stopped, let adjust = plusMinus(id) else { return }
        // Read and written in the store's turn: a refresh applying meanwhile keeps its branch and counts.
        await store.updateGit(id, adjust)
    }

    /// Sets +/− from the Diff watch's newest summary, read when the store applies it, if it diffs against the base this
    /// session's last refresh used (nil: no Diff watch shared).
    private func plusMinus(_ id: SessionID) -> (@Sendable (inout GitSummary) -> Void)? {
        guard let diffs, let baseRef = baseRefs[id] else { return nil }
        return { git in
            guard let files = diffs.files(id, baseRef: baseRef) else { return }
            (git.additions, git.deletions) = GitStatusService.totals(files)
        }
    }

    nonisolated static func totals(_ files: [DiffFileSummary]) -> (additions: Int, deletions: Int) {
        (files.reduce(0) { $0 + $1.additions }, files.reduce(0) { $0 + $1.deletions })
    }

    /// The wait before a rerun after `unchanged` runs in a row that published nothing: `debounce` doubled per such run,
    /// at most `max`.
    nonisolated static func backoff(debounce: Duration, unchanged: Int, max: Duration) -> Duration {
        var wait = debounce
        for _ in 0..<Swift.max(0, unchanged) where wait < max { wait *= 2 }
        return Swift.min(wait, max)
    }

    /// Recomputes the session's summary now and publishes it if it changed (also the test seam). True when it published.
    @discardableResult
    func refresh(_ id: SessionID) async -> Bool {
        guard !stopped, let session = await store.session(id), Self.isLive(session.status),
              let project = await store.project(session.projectID) else { return false }
        let ticket = (started[id] ?? 0) + 1
        started[id] = ticket
        // A transient failure (git failed or timed out) keeps the last published summary.
        let lane = watches[id]?.lane ?? GitGate.LaneRef(lane(id))
        guard case let .value(summary) = await GitGate.$laneRef.withValue(lane, operation: { await compute(session, in: project) })
        else { return false }
        guard !stopped, !Task.isCancelled, ticket > (applied[id] ?? 0) else { return false }
        // Archived meanwhile: its upsert clears git; don't bring it back.
        guard let current = await store.session(id), Self.isLive(current.status) else { return false }
        guard ticket > (applied[id] ?? 0) else { return false }
        applied[id] = ticket
        // +/− from the Diff watch's newest summary, read in the store's turn (it may have published while this ran).
        return ((try? await store.setGit(id, summary, adjust: plusMinus(id))) ?? nil) != nil
    }

    private enum Outcome {
        /// Publish this (nil: missing workspace or not a repo).
        case value(GitSummary?)
        /// Git failed for another reason (timeout, a lock, a crash): keep what was published.
        case keep
    }

    private func compute(_ session: Session, in project: Project) async -> Outcome {
        let workspace = session.workspace(in: project)
        guard FileManager.default.fileExists(atPath: workspace.path) else { return .value(nil) }
        let isWorktree: Bool
        let baseRef: String
        switch session.workspace {
        case .root:
            (isWorktree, baseRef) = (false, "HEAD")
        case let .worktree(_, _, stored, _):
            var configured = "HEAD"
            if stored == nil, let configs { configured = await configs.config(for: project).baseRef }
            (isWorktree, baseRef) = (true, stored ?? configured)
        }
        do {
            let status = try await computer.read(["status", "--porcelain=v2", "--branch"], in: workspace)
            // A Diff watch computes the same diff (#728): its summary, else this session's own.
            let files: [DiffFileSummary]
            baseRefs[session.id] = baseRef
            if let watched = diffs?.files(session.id, baseRef: baseRef) {
                files = watched
            } else {
                let base = await computer.base(workspace: workspace, isWorktree: isWorktree, baseRef: baseRef)
                files = try await computer.summary(workspace: workspace, base: base).files
            }
            let counts: (ahead: Int, behind: Int)? = isWorktree ? await aheadBehind(workspace, baseRef: baseRef) : nil
            let (additions, deletions) = Self.totals(files)
            return .value(Self.parse(status: status, additions: additions, deletions: deletions, baseAheadBehind: counts))
        } catch let error as GitError where Self.isNotARepository(error) {
            return .value(nil)
        } catch {
            Self.logger.debug("Git status of \(session.id, privacy: .public) kept: \(String(describing: error), privacy: .public)")
            return .keep
        }
    }

    /// Git's own refusal for a folder outside any repository (`LC_ALL=C`, so the text is stable).
    nonisolated static func isNotARepository(_ error: GitError) -> Bool {
        error.stderr.localizedCaseInsensitiveContains("not a git repository")
    }

    /// Commits on HEAD on none of `DiffComputer.baseTargets` (ahead: the Diff tab's commit list) and those on any of
    /// them not on HEAD (behind); zero when the base can't be resolved.
    private func aheadBehind(_ workspace: URL, baseRef: String) async -> (ahead: Int, behind: Int) {
        guard let targets = await computer.baseTargets(baseRef, in: workspace) else { return (0, 0) }
        guard let ahead = await count(["HEAD", "--not"] + targets, in: workspace),
              let behind = await count(targets + ["--not", "HEAD"], in: workspace) else { return (0, 0) }
        return (ahead, behind)
    }

    private func count(_ revisions: [String], in workspace: URL) async -> Int? {
        // `--end-of-options` is not used: `--not` must stay an option. Targets never start with "-" (`baseTargets`);
        // the closing `--` keeps a top-level `main/` from making `main` ambiguous.
        guard let output = try? await computer.read(["rev-list", "--count"] + revisions + ["--"], in: workspace) else { return nil }
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Parse

    /// Reads `git status --porcelain=v2 --branch`. Ahead/behind from `baseAheadBehind` (a worktree's base) when given,
    /// else from `# branch.ab` (upstream), else 0. A detached HEAD shows the short hash.
    nonisolated static func parse(status: String, additions: Int, deletions: Int, baseAheadBehind: (ahead: Int, behind: Int)?) -> GitSummary {
        var head: String?
        var oid: String?
        var upstream: (ahead: Int, behind: Int)?
        var dirty = 0
        for line in status.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("#") else {
                dirty += 1
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3 else { continue }
            switch parts[1] {
            case "branch.oid": oid = String(parts[2])
            case "branch.head": head = String(parts[2])
            case "branch.ab":
                let values = parts[2].split(separator: " ")
                if values.count == 2, let ahead = Int(values[0].dropFirst()), let behind = Int(values[1].dropFirst()) {
                    upstream = (ahead, behind)
                }
            default: break
            }
        }
        let detached = head == "(detached)"
        let branch = detached ? oid.flatMap { $0 == "(initial)" ? nil : String($0.prefix(7)) } : head
        let counts = baseAheadBehind ?? upstream ?? (0, 0)
        return GitSummary(
            branch: branch, detached: detached, additions: additions, deletions: deletions, ahead: counts.ahead, behind: counts.behind,
            dirtyFiles: dirty
        )
    }
}

/// At most `limit` holders at once. A freed slot goes to the oldest waiter whose lane is `.viewed` when the slot frees,
/// else the oldest (#728), so a viewed session's git never waits behind a backlog of background refreshes. A waiter's
/// lane is read at that moment: one following a `LaneRef` its session flipped to `.viewed` goes ahead too.
actor GitGate {
    enum Lane: Sendable, Equatable {
        /// A session some client shows (or a Diff tab follows).
        case viewed
        /// Everything else: refreshes of sessions nobody shows, ignore checks.
        case background
    }

    /// A lane its owner may change while commands wait (`GitStatusService`: one per watched session).
    final class LaneRef: Sendable {
        private let value: Mutex<Lane>
        init(_ lane: Lane) { value = Mutex(lane) }
        var lane: Lane { value.withLock { $0 } }
        func set(_ lane: Lane) { value.withLock { $0 = lane } }
    }

    /// The lane a `GatedRunner` without a fixed one queues its commands in, when no `laneRef` is set.
    @TaskLocal static var lane: Lane = .background
    /// Followed by a `GatedRunner` without a fixed lane; wins over `lane`.
    @TaskLocal static var laneRef: LaneRef?

    private let limit: Int
    private var held = 0
    private var nextWaiter: UInt64 = 0
    private struct Waiter {
        let id: UInt64
        let lane: LaneRef
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// In arrival order.
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = limit
    }

    /// Throws `CancellationError` when the caller is cancelled before or while waiting; a cancelled waiter holds no slot.
    func acquire(lane: Lane = .background) async throws {
        try await acquire(following: LaneRef(lane))
    }

    func acquire(following lane: LaneRef) async throws {
        try Task.checkCancellation()
        if held < limit {
            held += 1
            return
        }
        nextWaiter += 1
        let id = nextWaiter
        try await withTaskCancellationHandler {
            try await self.wait(id, lane: lane)
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func wait(_ id: UInt64, lane: LaneRef) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                waiters.append(Waiter(id: id, lane: lane, continuation: continuation))
            }
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    func release() {
        guard !waiters.isEmpty else {
            held -= 1
            return
        }
        // The slot passes straight to the next waiter.
        let index = waiters.firstIndex { $0.lane.lane == .viewed } ?? 0
        waiters.remove(at: index).continuation.resume()
    }

    /// The waiters' lanes now, in the order they'd be let in (for tests).
    func waitingLanes() -> [Lane] {
        let lanes = waiters.map(\.lane.lane)
        return lanes.filter { $0 == .viewed } + lanes.filter { $0 == .background }
    }
}

/// Runs each command through `gate`, so no more than its limit of git processes run at once. Queues in `lane` when set,
/// else following the calling task's `GitGate.laneRef`, else in its `GitGate.lane`.
struct GatedRunner: CommandRunning {
    let base: any CommandRunning
    let gate: GitGate
    var lane: GitGate.Lane?

    init(base: any CommandRunning, gate: GitGate, lane: GitGate.Lane? = nil) {
        self.base = base
        self.gate = gate
        self.lane = lane
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
            input: nil
        )
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        input: Data?
    ) async throws -> CommandResult {
        try await gated {
            try await base.run(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
                input: input
            )
        }
    }

    func runData(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        outputLimit: Int
    ) async throws -> DataCommandResult {
        try await gated {
            try await base.runData(
                executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
                outputLimit: outputLimit
            )
        }
    }

    /// Runs `body` holding one of the gate's slots, released however it ends.
    private func gated<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        try await gate.acquire(following: lane.map(GitGate.LaneRef.init) ?? GitGate.laneRef ?? GitGate.LaneRef(GitGate.lane))
        do {
            let result = try await body()
            await gate.release()
            return result
        } catch {
            await gate.release()
            throw error
        }
    }
}
