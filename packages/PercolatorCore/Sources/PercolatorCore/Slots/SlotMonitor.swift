import Dispatch
import Foundation
import os
import PercolatorProtocol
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
    private let source: @Sendable () async -> [String: String]
    private var resolving: Task<[String: String], Never>?

    let sessions: StateStore
    let control: any SlotQueueControl
    /// `slots.follow`'s streams (`xcslot follow`).
    let timelineStream: any SlotTimelineStreaming
    let pollInterval: Duration
    /// The live agents' command calls and the process tree (#1101, `SlotCallMatcher`); no live agent = no tree read.
    private let calls: (@Sendable () async -> [AgentCommandCalls])?
    private let processTree: @Sendable () -> ProcessTree
    /// Where the merge queues keep their worktrees (#1609); nil: their jobs aren't marked.
    let mergeQueueRoot: URL?
    /// When each landing ran: names past runs (`MergeQueue.landingSpans`).
    private(set) var landings: @Sendable () async -> [MergeQueueLandingSpan] = { [] }
    let io = DispatchQueue(label: "percolator.slots.io")
    /// Respawn backoffs (watch, follow); tests inject a `ManualClock`.
    let clock: any Clock<Duration>
    /// Live `slots.follow` streams (`SlotMonitor+Timeline.swift`), stopped on shutdown.
    let timelineFollows = TimelineFollows()
    private var subscribers: [UUID: AsyncStream<SlotSnapshot>.Continuation] = [:]
    private var latest = SlotSnapshot.empty
    /// The booted inventory's last list (#1304), part of every snapshot; nil until it reports.
    private var simulators: [BootedSimulator]?
    /// The cap the eviction judged the last list against (#1305); nil = off or not reported.
    private var simulatorCap: Int?
    private var screenRunSink: (@Sendable (Date) async -> Void)?
    private let watch: any SlotStatusWatching
    /// Respawn delays after a watch ends; the last repeats. Reset once a watch lives through a re-map tick with a line.
    static let respawnBackoff: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)]
    private var watching = false
    /// +1 per spawn and per stop: a line or an end from an older watch is ignored.
    private var generation = 0
    private var child: SlotWatchChild?
    /// The environment the current watch runs in (set when it starts; respawns reuse it).
    private var watchEnvironment: [String: String]?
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

    /// - Parameter environment: what every `xcslot` call gets (the store, budgets and the memory gate, #696; the
    ///   environment agents' xcslot runs under, not percolatord's launchd one), read on the first `slots.*` request, never
    ///   at startup.
    /// - Parameter xcslot: the bundled binary; nil = no queue (empty snapshots, requests fail).
    /// - Parameter pollInterval: the session re-map tick.
    /// - Parameter watch: the status stream (default: `xcslot watch`).
    /// - Parameter control: on-demand status, actions and timelines (default: `xcslot` per call).
    /// - Parameter timelineStream: `slots.follow`'s streams (default: `xcslot follow`).
    /// - Parameter calls: the live agents' command calls, matched to jobs through `processTree` (#1101).
    /// - Parameter mergeQueueRoot: `PercolatorPaths.mergeQueueRoot`.
    init(
        environment: @escaping @Sendable () async -> [String: String], sessions: StateStore, xcslot: URL? = XcslotHelper.url,
        pollInterval: Duration = .seconds(2), clock: any Clock<Duration> = ContinuousClock(),
        watch: (any SlotStatusWatching)? = nil, control: (any SlotQueueControl)? = nil, timelineStream: (any SlotTimelineStreaming)? = nil,
        calls: (@Sendable () async -> [AgentCommandCalls])? = nil,
        processTree: @escaping @Sendable () -> ProcessTree = ProcessTree.live, mergeQueueRoot: URL? = nil
    ) {
        self.source = environment
        self.calls = calls
        self.processTree = processTree
        self.mergeQueueRoot = mergeQueueRoot
        self.sessions = sessions
        self.pollInterval = pollInterval
        self.clock = clock
        self.watch = watch ?? XcslotStatusWatch(binary: xcslot)
        self.control = control ?? XcslotQueueControl(binary: xcslot)
        self.timelineStream = timelineStream ?? XcslotTimelineStream(binary: xcslot)
    }

    func setLandings(_ landings: @escaping @Sendable () async -> [MergeQueueLandingSpan]) { self.landings = landings }

    /// Single-flight: concurrent first calls share one resolution.
    func environment() async -> [String: String] {
        if let resolving { return await resolving.value }
        let source = source
        let task = Task { Self.queueEnvironment(await source()) }
        resolving = task
        return await task.value
    }

    /// `XCSLOT_LIVENESS=pid` only in DEBUG builds with `PERCOLATOR_SLOTS_PID_LIVENESS=1` (UI tests write tickets without
    /// holding their locks); an inherited one never passes.
    static func queueEnvironment(_ environment: [String: String]) -> [String: String] {
        var queue = environment
        queue[SlotsEnvironment.liveness] = nil
        #if DEBUG
        if environment["PERCOLATOR_SLOTS_PID_LIVENESS"] == "1" { queue[SlotsEnvironment.liveness] = "pid" }
        #endif
        return queue
    }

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
        guard let output = await control.run(.status, environment: await environment()),
              case .status(let status) = SlotsWatchLine.decode(String(decoding: output, as: UTF8.self)) else { return nil }
        return status
    }

    /// An action's document; anything else is `internalError`, except a cancel's `notFound` and a `config.json` write's
    /// (budget, cores) `invalidConfig` (`configFileInvalid`).
    private func act<Document: Decodable & Sendable & Equatable>(
        _ request: SlotQueueRequest, kind: String, as: Document.Type, failure: String
    ) async throws {
        guard let output = await control.run(request, environment: await environment()) else {
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot couldn't be run")
        }
        switch SlotsQueueReply<Document>.decode(output, kind: kind) {
        case .value:
            return  // xcslot's watch prints the change
        case .error(let error) where error.code == .notFound && kind == SlotsCancelled.kind:
            throw ProtocolError(code: .notFound, message: error.message)
        case .error(let error) where error.code == .invalidConfig && [SlotsBudgetSet.kind, SlotsCoresSet.kind].contains(kind):
            throw ProtocolError(code: .configFileInvalid, message: "xcslot config.json can't be updated: \(error.message)")
        case .error(let error):
            throw ProtocolError(code: .internalError, message: "\(failure): \(error.message)")
        case .unsupported(let api):
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot answered api \(api)")
        case .malformed:
            throw ProtocolError(code: .internalError, message: "\(failure): xcslot's answer was unreadable")
        }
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

    /// Whether xcslot holds a job (waiting or running) mapped to `session` now (#1366: a turn's held `unread` waits on it):
    /// the followed snapshot while a client subscribes, else a fresh `xcslot status`; false when that can't be read, and
    /// after `shutdown`.
    func hasLiveJob(of session: SessionID) async -> Bool {
        guard !shuttingDown else { return false }
        if !subscribers.isEmpty { return latest.jobs.contains { $0.sessionID == session } }
        guard let status = await queueStatus(), !shuttingDown else { return false }
        return await map(status).jobs.contains { $0.sessionID == session }
    }

    /// Whether xcslot holds any job (waiting or running, any session or none) now (#714: keeps the Mac awake past an
    /// agent's turn): the followed snapshot while a client subscribes, else a fresh `xcslot status`; false when that
    /// can't be read, and after `shutdown`.
    func hasLiveJobs() async -> Bool {
        guard !shuttingDown else { return false }
        if !subscribers.isEmpty { return !latest.jobs.isEmpty }
        guard let status = await queueStatus(), !shuttingDown else { return false }
        return status.pools.contains { !$0.running.isEmpty || !$0.waiting.isEmpty }
    }

    /// Whether xcslot holds a waiting ticket for memory (#685) now: the followed snapshot while a client subscribes (the
    /// watch keeps it current), else a fresh `xcslot status` (the last snapshot may be stale then); false when that can't
    /// be read, and after `shutdown`.
    func isHoldingForMemory() async -> Bool {
        guard !shuttingDown else { return false }
        if !subscribers.isEmpty { return latest.jobs.contains { $0.memoryWait != nil } }
        guard let status = await queueStatus(), !shuttingDown else { return false }
        return status.pools.contains { pool in pool.waiting.contains { $0.hold?.kind == SlotsStatus.Hold.memoryKind } }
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
        let environment = await environment()
        // A stop (and maybe a newer start) while resolving owns the watch now.
        guard watching, !shuttingDown, generation == before else { return }
        watchEnvironment = environment
        spawn(environment)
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
    private func spawn(_ environment: [String: String]) {
        generation += 1
        let generation = generation
        spawns += 1
        awaitingFirst = true
        lineSinceTick = false
        let started: SlotWatchChild
        do {
            started = try watch.start(environment: environment)
        } catch {
            reportUnusable(environment, "xcslot watch didn't start: \(error)")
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
        guard generation == self.generation, !shuttingDown, let environment = watchEnvironment else { return }
        lineSinceTick = true
        switch SlotsWatchLine.decode(line) {
        case .status(let decoded):
            status = decoded
            reportedUnusable = false
        case .unavailable(let unavailable):
            status = nil
            reportUnusable(environment, unavailable.reason)
        case .screenRun(let event):
            await screenRunSink?(event.at)
            return
        case .other:
            return
        case .unsupported(let api):
            status = nil
            reportUnusable(environment, "xcslot watch printed api \(api), not \(SlotsAPI.current)")
        case .malformed:
            status = nil
            reportUnusable(environment, "xcslot watch printed a line that isn't api \(SlotsAPI.current) JSON")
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
        guard watching, !shuttingDown, generation == self.generation, child == nil, let watchEnvironment else { return }
        spawn(watchEnvironment)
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

    private func reportUnusable(_ environment: [String: String], _ reason: String) {
        guard !reportedUnusable else { return }
        let home = environment[SlotsEnvironment.home] ?? "default"
        Self.logger.error("xcslot store of \(home, privacy: .public) unusable: \(reason, privacy: .public)")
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
        return await map(status)
    }

    /// `status` mapped to sessions and tool calls (on `io`).
    private func map(_ status: SlotsStatus) async -> SlotSnapshot {
        let state = await sessions.snapshot
        let jobs = status.pools.flatMap { pool in
            (pool.running + pool.waiting).map { (id: SlotSessionMapper.jobID(pool: pool.name, seq: $0.seq), pid: $0.pid) }
        }
        let agents = jobs.isEmpty ? [] : await calls?() ?? []
        let processTree = processTree
        let mergeQueueRoot = mergeQueueRoot
        return (try? await onIO {
            // No live agent: no call to match nor to keep a terminal's job off (#1110), so no tree read.
            let tree = agents.isEmpty ? nil : processTree()
            let toolUseIDs = tree.map { SlotCallMatcher.toolUseIDs(jobs: jobs, agents: agents, tree: $0) } ?? [:]
            let outside = tree.map { SlotCallMatcher.outsideAgents(jobs: jobs, agents: agents, tree: $0) } ?? []
            return SlotSessionMapper.map(
                status, sessions: state.sessions, projects: state.projects, toolUseIDs: toolUseIDs, outsideAgents: outside,
                mergeQueue: { path in
                    mergeQueueRoot.flatMap { SlotSessionMapper.mergeQueueCheck(path, queues: state.mergeQueues, root: $0) }
                })
        }) ?? SlotSnapshot(revision: 0, pools: [], jobs: [])
    }

    /// New content gets the next revision and goes to every subscriber; the same content again goes nowhere.
    private func publish(_ snapshot: SlotSnapshot) {
        guard snapshot.pools != latest.pools || snapshot.jobs != latest.jobs || simulators != latest.simulators
            || simulatorCap != latest.simulatorCap else { return }
        latest = SlotSnapshot(
            revision: latest.revision + 1, pools: snapshot.pools, jobs: snapshot.jobs, simulators: simulators,
            simulatorCap: simulatorCap)
        for continuation in subscribers.values { continuation.yield(latest) }
    }

    /// The booted simulators as of now: a change is a new snapshot like a pool's.
    /// `cap`: the eviction's (#1305), nil = off.
    func setSimulators(_ list: [BootedSimulator], cap: Int? = nil) {
        simulators = list
        simulatorCap = cap
        guard !shuttingDown else { return }
        publish(latest)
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

    /// Puts `checkout`'s builds first (the merge queue's worktree, #1590, which maps to no session), unless another checkout
    /// has an unexpired priority: the person's choice stands. Best effort.
    func prioritize(checkout: String, minutes: Int) async {
        let pools = await queueStatus()?.pools ?? []
        guard !pools.contains(where: { ($0.priority?.worktree).map { $0 != checkout } ?? false }) else { return }
        try? await act(
            .prioritize(worktree: checkout, minutes: minutes, exclude: []), kind: SlotsPrioritized.kind, as: SlotsPrioritized.self,
            failure: "Couldn't write the slot priority")
    }

    /// Whether a build of `checkout` (canonical), and of none of `others` inside it, is queued or running now; false when the
    /// queue can't be read.
    func hasBuild(in checkout: String, except others: [String] = []) async -> Bool {
        let tickets = await ticketWorktrees() ?? []
        guard !tickets.isEmpty else { return false }
        return (try? await onIO {
            let ignoresCase = URL(fileURLWithPath: checkout, isDirectory: true).isOnCaseInsensitiveVolume
            return tickets.contains { ticket in
                let path = URL(fileURLWithPath: ticket.worktree, isDirectory: true).canonicalized.path
                return Confinement.isInside(path, checkout, caseInsensitive: ignoresCase)
                    && !others.contains { Confinement.isInside(path, $0, caseInsensitive: ignoresCase) }
            }
        }) ?? false
    }

    /// `pool`'s machine-wide budget (`xcslot budget`); xcslot's watch prints it (root vnode).
    func setBudget(pool: String, budget: Int) async throws {
        try await act(
            .budget(pool: pool, budget: budget), kind: SlotsBudgetSet.kind, as: SlotsBudgetSet.self,
            failure: "Couldn't write the \(pool) budget")
    }

    /// The machine-wide "cores per build" (`xcslot cores`, #1299); the watch prints it like a budget.
    func setCoresPerBuild(_ setting: SlotsCoresPerBuild) async throws {
        try await act(
            .cores(setting.text), kind: SlotsCoresSet.kind, as: SlotsCoresSet.self, failure: "Couldn't write the cores per build")
    }

    /// `xcode`, `vm` and every pool the store holds (an unreadable store adds none).
    func poolNames() async -> Set<String> {
        let listed = await queueStatus()?.pools.map(\.name) ?? []
        return Set(listed).union([SlotsPools.xcode, SlotsPools.vm])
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
