import Dispatch
import Foundation
import os
import PercolatorProtocol
import Slots
import SlotsClient

/// Supplies the machine-wide build/test queue for `slots.*`; implemented by `SlotMonitor`.
protocol SlotSubscribing: Sendable {
    /// The queue now, then every later change (newest only).
    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>)
    /// `notFound` for an unknown or archived session.
    func prioritize(_ params: SlotPrioritizeParams) async throws
    /// `notFound` when xcslot finds no live job of that id.
    func cancel(_ params: SlotCancelParams) async throws
    /// Job `<pool>:<seq>`'s timeline: `invalidRequest` for a malformed id, `notFound` when xcslot has none.
    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow
    /// The retained timelines, newest first, mapped to sessions.
    func timelines() async throws -> [SlotTimelineSummary]
    func shutdown() async
}

/// While anyone subscribes, supervises one `xcslot watch --json` (`SlotStatusWatching`: respawned with backoff when it
/// exits), maps its status lines to sessions, and pushes a snapshot only when its content changed. Requests go through
/// `xcslot`'s JSON API (`SlotQueueControl`): the daemon never writes the store.
actor SlotMonitor: SlotSubscribing {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")
    static let defaultPriorityMinutes = 30
    /// Longest `slots.prioritize` honoured (a day); longer requests are clamped.
    static let maxPriorityMinutes = 24 * 60

    /// Resolved on first use: the daemon's injected environment may take a while (or never answer), and must not hold up
    /// startup or any other request.
    private let source: @Sendable () async -> Resolved
    private var resolving: Task<Resolved, Never>?

    /// The store and the environment its budgets and memory gate are read with (#696).
    struct Resolved: Sendable {
        let store: SlotStore
        let environment: [String: String]
    }

    /// A store monitor's default environment (tests): this process's, memory pressure pinned normal so kernel pressure
    /// during a loaded run never changes a snapshot.
    static var storeEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["XCSLOT_MEMORY_PRESSURE": "normal"]) { $1 }
    }
    let sessions: StateStore
    let control: any SlotQueueControl
    /// `slots.follow`'s streams (`xcslot follow`).
    let timelineStream: any SlotTimelineStreaming
    let pollInterval: Duration
    let io = DispatchQueue(label: "percolator.slots.io")
    /// Respawn backoffs (watch, follow); tests inject a `ManualClock`.
    let clock: any Clock<Duration>
    /// Live `slots.follow` streams (`SlotMonitor+Timeline.swift`), stopped on shutdown.
    let timelineFollows = TimelineFollows()
    private var subscribers: [UUID: AsyncStream<SlotSnapshot>.Continuation] = [:]
    private var latest = SlotSnapshot.empty
    private var screenRunSink: (@Sendable (Date) async -> Void)?
    private let watch: any SlotStatusWatching
    /// Respawn delays after a watch ends; the last repeats. Reset once a watch lives through a re-map tick with a line.
    static let respawnBackoff: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)]
    private var watching = false
    /// +1 per spawn and per stop: a line or an end from an older watch is ignored.
    private var generation = 0
    private var child: SlotWatchChild?
    /// The store and environment the current watch runs on (set when it starts; respawns reuse it).
    private var watchResolved: Resolved?
    private var tickTask: Task<Void, Never>?
    private var readerTask: Task<Void, Never>?
    private var backoffTask: Task<Void, Never>?
    /// The current watch hasn't printed (nor ended) yet: `subscribe` waits for its first line.
    private var awaitingFirst = false
    private var firstWaiters: [CheckedContinuation<Void, Never>] = []
    private var failures = 0
    private var lineSinceTick = false
    /// The last status line (nil = none yet, or the store/watch is unusable: an empty queue).
    private var status: SlotsStatus?
    /// Watches started so far (tests).
    private(set) var spawns = 0
    private var refreshing = false
    private var dirty = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var reportedUnusable = false
    /// How many times an unusable store was logged (tests).
    private(set) var unusableReports = 0
    private(set) var shuttingDown = false
    /// `subscribe` calls still reading the store: they keep the watch alive like a subscriber.
    private var joining = 0

    /// - Parameter beforeArming: tests: runs on the watch queue before the in-process watch opens its first sources (a
    ///   slow start); ignored with an injected `watch`.
    /// - Parameter environment: budgets and memory gate (`SlotStore.snapshot(environment:)`).
    /// - Parameter pollInterval: the in-process watch's poll and the session re-map tick.
    /// - Parameter watch: the status stream (default: `StatusWatch` in process on `store`).
    /// - Parameter control: on-demand status, actions and timelines (default: in process on `store`).
    /// - Parameter timelineStream: `slots.follow`'s streams (default: in process on `store`, polling every `pollInterval`).
    init(
        store: SlotStore, sessions: StateStore, environment: [String: String] = SlotMonitor.storeEnvironment,
        pollInterval: Duration = .seconds(2), clock: any Clock<Duration> = ContinuousClock(), beforeArming: (@Sendable () -> Void)? = nil,
        watch: (any SlotStatusWatching)? = nil, control: (any SlotQueueControl)? = nil, timelineStream: (any SlotTimelineStreaming)? = nil
    ) {
        self.init(
            source: { Resolved(store: store, environment: environment) }, sessions: sessions, pollInterval: pollInterval,
            clock: clock, watch: watch ?? InProcessStatusWatch(interval: pollInterval, beforeArming: beforeArming),
            control: control ?? InProcessQueueControl(),
            timelineStream: timelineStream ?? InProcessTimelineStream(pollInterval: pollInterval, clock: clock)
        )
    }

    private init(
        source: @escaping @Sendable () async -> Resolved, sessions: StateStore, pollInterval: Duration,
        clock: any Clock<Duration> = ContinuousClock(), watch: any SlotStatusWatching, control: any SlotQueueControl,
        timelineStream: any SlotTimelineStreaming
    ) {
        self.source = source
        self.sessions = sessions
        self.pollInterval = pollInterval
        self.clock = clock
        self.watch = watch
        self.control = control
        self.timelineStream = timelineStream
    }

    /// The store `XCSLOT_HOME` names in `environment` (like the `xcslot` CLI), else the default one; `environment` is read
    /// on the first `slots.*` request, never at startup; budgets and the memory gate read it too (the environment agents'
    /// xcslot runs under, not percolatord's launchd one). `xcslot`: the bundled binary whose `watch` is supervised and
    /// that answers requests (nil: both in process).
    init(environment: @escaping @Sendable () async -> [String: String], sessions: StateStore, xcslot: URL? = nil) {
        self.init(
            source: {
                let environment = await environment()
                return Resolved(store: await SlotMonitor.resolveStore { environment }, environment: environment)
            },
            sessions: sessions, pollInterval: .seconds(2),
            watch: xcslot.map { XcslotStatusWatch(binary: $0) } ?? InProcessStatusWatch(),
            control: xcslot.map { XcslotQueueControl(binary: $0) } ?? InProcessQueueControl(),
            timelineStream: xcslot.map { XcslotTimelineStream(binary: $0) } ?? InProcessTimelineStream()
        )
    }

    /// The store `XCSLOT_HOME` names in `environment`, else the default one (shared with the archive cleaner).
    static func resolveStore(environment: @Sendable () async -> [String: String]) async -> SlotStore {
        let environment = await environment()
        return SlotStore(root: SlotStore.defaultRoot(environment: environment), liveness: liveness(environment: environment))
    }

    /// Single-flight: concurrent first calls share one resolution.
    func resolved() async -> Resolved {
        if let resolving { return await resolving.value }
        let source = source
        let task = Task { await source() }
        resolving = task
        return await task.value
    }

    func resolvedStore() async -> SlotStore { await resolved().store }

    /// The `worktree` of every ticket running or waiting, as written, and whether it runs; nil when the queue can't be
    /// read (#801: a disposable sweep then skips rather than guess).
    func ticketWorktrees() async -> [TicketPlace]? {
        await queueStatus()?.pools.flatMap { pool in
            pool.running.map { TicketPlace(worktree: $0.worktree, running: true) }
                + pool.waiting.map { TicketPlace(worktree: $0.worktree, running: false) }
        }
    }

    /// A fresh `xcslot status`; nil when it can't be run or read.
    private func queueStatus() async -> SlotsStatus? {
        let resolved = await resolved()
        guard let output = await control.run(.status, store: resolved.store, environment: resolved.environment),
              case .status(let status) = SlotsWatchLine.decode(String(decoding: output, as: UTF8.self)) else { return nil }
        return status
    }

    /// An action's document; anything else is `internalError`, except a cancel's `notFound` and a budget's
    /// `invalidConfig` (`configFileInvalid`).
    private func act<Document: Decodable & Sendable & Equatable>(
        _ request: SlotQueueRequest, kind: String, as: Document.Type, failure: String
    ) async throws {
        let resolved = await resolved()
        guard let output = await control.run(request, store: resolved.store, environment: resolved.environment) else {
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot couldn't be run")
        }
        switch SlotsQueueReply<Document>.decode(output, kind: kind) {
        case .value:
            return  // xcslot's watch prints the change
        case .error(let error) where error.code == .notFound && kind == SlotsCancelled.kind:
            throw ProtocolError(code: .notFound, message: error.message)
        case .error(let error) where error.code == .invalidConfig && kind == SlotsBudgetSet.kind:
            throw ProtocolError(code: .configFileInvalid, message: "xcslot config.json can't be updated: \(error.message)")
        case .error(let error):
            throw ProtocolError(code: .internalError, message: "\(failure): \(error.message)")
        case .unsupported(let api):
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot answered api \(api)")
        case .malformed:
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot's answer was unreadable")
        }
    }

    /// `.pidAlive` only in DEBUG builds with `PERCOLATOR_SLOTS_PID_LIVENESS=1` (UI tests write tickets without holding
    /// their locks); `.flock` otherwise.
    static func liveness(environment: [String: String]) -> Liveness {
        #if DEBUG
        if environment["PERCOLATOR_SLOTS_PID_LIVENESS"] == "1" { return .pidAlive }
        #endif
        return .flock
    }

    /// Where the watch's `screenRun` lines go (`VMImageSetup`).
    func onScreenRun(_ action: @escaping @Sendable (Date) async -> Void) { screenRunSink = action }

    // MARK: Subscribe

    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        let (stream, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        guard !shuttingDown else {
            continuation.finish()
            return (latest, stream)
        }
        // Until registered this call holds the watch (`drop`): the last subscriber leaving meanwhile must not stop it.
        joining += 1
        await startWatching()
        // xcslot opens its sources before its first read, so every change after the first line comes as a later line
        // (#615). A running watch already printed: its last line is current.
        if awaitingFirst { await withCheckedContinuation { firstWaiters.append($0) } }
        await refresh()
        joining -= 1
        guard !shuttingDown else {
            continuation.finish()
            return (latest, stream)
        }
        // Nothing suspends from reading `latest` to registering, so the stream continues exactly where the snapshot ends.
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id) }
        }
        return (latest, stream)
    }

    /// Subscribers now (tests).
    func subscriberCount() -> Int { subscribers.count }

    /// `subscribe` calls not yet registered (tests).
    var joiningCount: Int { joining }

    /// Whether a watch is supervised (tests).
    var isWatching: Bool { watching }

    func shutdown() {
        shuttingDown = true
        timelineFollows.stopAll()
        stopWatching()
        let ending = subscribers.values
        subscribers = [:]
        for continuation in ending { continuation.finish() }
    }

    private func drop(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil, subscribers.isEmpty, joining == 0 else { return }
        stopWatching()
    }

    // MARK: Watch supervision

    private func startWatching() async {
        guard !watching, !shuttingDown else { return }
        watching = true
        failures = 0
        // Waiting from here: a `subscribe` joining while the store resolves must not answer before the first line.
        awaitingFirst = true
        let before = generation
        let resolved = await resolved()
        // A stop (and maybe a newer start) while resolving owns the watch now.
        guard watching, !shuttingDown, generation == before else { return }
        watchResolved = resolved
        spawn(resolved)
        let tick = pollInterval, clock = clock
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: tick) } catch { return }
                await self?.tick()
            }
        }
    }

    private func stopWatching() {
        watching = false
        generation += 1
        child?.stop()
        child = nil
        for task in [tickTask, readerTask, backoffTask] { task?.cancel() }
        (tickTask, readerTask, backoffTask) = (nil, nil, nil)
        status = nil
        resumeFirstWaiters()
    }

    /// Synchronous from the generation check to `child` being set: no suspension lets a stop or second spawn in between.
    private func spawn(_ resolved: Resolved) {
        generation += 1
        let generation = generation
        spawns += 1
        awaitingFirst = true
        lineSinceTick = false
        let started: SlotWatchChild
        do {
            started = try watch.start(store: resolved.store, environment: resolved.environment)
        } catch {
            reportUnusable(resolved.store, "xcslot watch didn't start: \(error)")
            ended(generation, gotLine: false)
            return
        }
        child = started
        readerTask = Task { [weak self] in
            var gotLine = false
            for await line in started.lines {
                gotLine = true
                await self?.received(line, generation: generation)
            }
            await self?.ended(generation, gotLine: gotLine, reason: started.ended())
        }
    }

    private func received(_ line: String, generation: Int) async {
        guard generation == self.generation, !shuttingDown, let store = watchResolved?.store else { return }
        lineSinceTick = true
        switch SlotsWatchLine.decode(line) {
        case .status(let decoded):
            status = decoded
            reportedUnusable = false
        case .unavailable(let unavailable):
            status = nil
            reportUnusable(store, unavailable.reason)
        case .screenRun(let event):
            await screenRunSink?(event.at)
            return
        case .other:
            return
        case .unsupported(let api):
            status = nil
            reportUnusable(store, "xcslot watch printed api \(api), not \(SlotsAPI.current)")
        case .malformed:
            status = nil
            reportUnusable(store, "xcslot watch printed a line that isn't api \(SlotsAPI.current) JSON")
        }
        resumeFirstWaiters()
        await refresh()
    }

    /// Respawns after `respawnBackoff`. A watch that ended without a line has nothing current: the queue reads empty until
    /// the next one prints.
    private func ended(_ generation: Int, gotLine: Bool, reason: String? = nil) {
        guard generation == self.generation else { return }
        child = nil
        readerTask = nil
        if let reason { Self.logger.notice("xcslot watch ended (\(reason, privacy: .public)); respawning") }
        if !gotLine { status = nil }
        resumeFirstWaiters()
        guard watching, !shuttingDown else { return }
        let delay = Self.respawnBackoff[min(failures, Self.respawnBackoff.count - 1)]
        failures += 1
        let clock = clock
        backoffTask = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.respawn(generation)
        }
        if !gotLine, !subscribers.isEmpty { Task { [weak self] in await self?.refresh() } }
    }

    /// No suspension before `spawn`: the guard still holds when it runs.
    private func respawn(_ generation: Int) {
        backoffTask = nil
        guard watching, !shuttingDown, generation == self.generation, child == nil, let watchResolved else { return }
        spawn(watchResolved)
    }

    /// Every `pollInterval` while watching: re-map (sessions change without a line); a watch that printed since the last
    /// tick and still runs resets the backoff.
    private func tick() async {
        guard watching, !shuttingDown else { return }
        if child != nil, lineSinceTick { failures = 0 }
        lineSinceTick = false
        if !subscribers.isEmpty { await refresh() }
    }

    private func resumeFirstWaiters() {
        awaitingFirst = false
        let waiting = firstWaiters
        firstWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    private func reportUnusable(_ store: SlotStore, _ reason: String) {
        guard !reportedUnusable else { return }
        Self.logger.error("xcslot store at \(store.root.path, privacy: .public) unusable: \(reason, privacy: .public)")
        reportedUnusable = true
        unusableReports += 1
    }

    // MARK: Refresh

    /// Maps the last status (on `io`) and publishes it. Calls during a map wait for a map that starts after them.
    private func refresh() async {
        dirty = true
        if refreshing {
            await withCheckedContinuation { refreshWaiters.append($0) }
            return
        }
        refreshing = true
        while dirty, !shuttingDown {
            dirty = false
            let waiting = refreshWaiters
            refreshWaiters = []
            publish(await read())
            for waiter in waiting { waiter.resume() }
        }
        refreshing = false
        let waiting = refreshWaiters
        refreshWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    private func read() async -> SlotSnapshot {
        guard let status else { return SlotSnapshot(revision: 0, pools: [], jobs: []) }
        let state = await sessions.snapshot
        return (try? await onIO {
            SlotSessionMapper.map(status, sessions: state.sessions, projects: state.projects)
        }) ?? SlotSnapshot(revision: 0, pools: [], jobs: [])
    }

    /// New content gets the next revision and goes to every subscriber; the same content again goes nowhere.
    private func publish(_ snapshot: SlotSnapshot) {
        guard snapshot.pools != latest.pools || snapshot.jobs != latest.jobs else { return }
        latest = SlotSnapshot(revision: latest.revision + 1, pools: snapshot.pools, jobs: snapshot.jobs)
        for continuation in subscribers.values { continuation.yield(latest) }
    }

    func onIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            io.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: Requests

    func prioritize(_ params: SlotPrioritizeParams) async throws {
        guard let session = await sessions.session(params.sessionID), session.status != .archived,
              let project = await sessions.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No session \(params.sessionID)")
        }
        let minutes = params.minutes ?? Self.defaultPriorityMinutes
        guard minutes > 0 else { throw ProtocolError(code: .invalidRequest, message: "minutes must be positive") }
        let workspace = session.workspace(in: project)
        let queued = await queueStatus()?.pools.flatMap { $0.running + $0.waiting }.map(\.worktree) ?? []
        let state = await sessions.snapshot
        // realpath on `io`: the filesystem may be slow. Sessions nested inside this one's root (a project root's
        // worktrees) own their jobs (`SlotSessionMapper`), so their jobs don't ride on this priority; nor do queued jobs
        // of other checkouts inside it (an outside tool's worktrees), which map to no enclosing session.
        let (root, nested) = try await onIO {
            let root = workspace.canonicalized.path
            return (root, SlotSessionMapper.nestedRoots(under: root, sessions: state.sessions, projects: state.projects, queued: queued))
        }
        try await act(
            .prioritize(worktree: root, minutes: min(minutes, Self.maxPriorityMinutes), exclude: nested),
            kind: SlotsPrioritized.kind, as: SlotsPrioritized.self, failure: "Couldn't write the slot priority")
    }

    /// `pool`'s machine-wide budget (`xcslot budget`); xcslot's watch prints it (root vnode).
    func setBudget(pool: String, budget: Int) async throws {
        try await act(
            .budget(pool: pool, budget: budget), kind: SlotsBudgetSet.kind, as: SlotsBudgetSet.self,
            failure: "Couldn't write the \(pool) budget")
    }

    /// `xcode`, `vm` and every pool the store holds (an unreadable store adds none).
    func poolNames() async -> Set<String> {
        let listed = await queueStatus()?.pools.map(\.name) ?? []
        return Set(listed).union([PoolConfig.xcodePool, PoolConfig.vmPool])
    }

    func cancel(_ params: SlotCancelParams) async throws {
        guard let (pool, seq) = Self.parseJobID(params.jobID) else {
            throw ProtocolError(code: .invalidRequest, message: "Malformed job id \(params.jobID)")
        }
        // The CLI reads a leading `-` as an option; no such pool holds a job.
        guard !pool.hasPrefix("-") else { throw ProtocolError(code: .notFound, message: "No live job \(params.jobID)") }
        try await act(
            .cancel(jobID: "\(pool):\(seq)"), kind: SlotsCancelled.kind, as: SlotsCancelled.self,
            failure: "Couldn't cancel job \(params.jobID)")
    }

    /// `<pool>:<seq>`.
    static func parseJobID(_ id: String) -> (pool: String, seq: UInt64)? { SlotsJobID.parse(id) }
}

/// Where an xcslot ticket's build works (`SlotMonitor.ticketWorktrees`): a queued one (`running` false) hasn't started.
struct TicketPlace: Sendable, Hashable {
    var worktree: String
    var running: Bool
}
