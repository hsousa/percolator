import Darwin
import Dispatch
import Foundation
import os
import PercolatorProtocol
import Slots

/// Supplies the machine-wide build/test queue for `slots.*`; implemented by `SlotMonitor`.
protocol SlotSubscribing: Sendable {
    /// The queue now, then every later change (newest only).
    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>)
    /// `notFound` for an unknown or archived session.
    func prioritize(_ params: SlotPrioritizeParams) async throws
    /// `notFound` unless the job is live (its ticket re-read right before signalling) and its pid still exists.
    func cancel(_ params: SlotCancelParams) async throws
    /// Job `<pool>:<seq>`'s timeline: `invalidRequest` for a malformed id, `notFound` without a timeline dir.
    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow
    /// The retained timelines, newest first, mapped to sessions.
    func timelines() async throws -> [SlotTimelineSummary]
    func shutdown() async
}

/// Watches the `xcslot` store read-only (it never enqueues or admits) while anyone subscribes, maps jobs to sessions, and
/// pushes a snapshot only when its content changed. Every store call blocks on `flock`, so it runs on `io`, never on the
/// cooperative pool.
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
    private let signal: @Sendable (Int32, Int32) -> Int32
    let pollInterval: Duration
    let io = DispatchQueue(label: "percolator.slots.io")
    /// Timeline reads (`live/`, no store lock): kept off `io` so a follow's reads and a flock-blocked store call never wait
    /// on each other.
    let timelineIO = DispatchQueue(label: "percolator.slots.timeline-io")
    /// Paces timeline deltas (`SlotTimelineFollow`); tests inject a `ManualClock`.
    let clock: any Clock<Duration>
    static let timelineBatch: Duration = .milliseconds(250)
    /// Live `slots.follow` watches (`SlotMonitor+Timeline.swift`), stopped on shutdown.
    let timelineFollows = TimelineFollows()
    private var subscribers: [UUID: AsyncStream<SlotSnapshot>.Continuation] = [:]
    private var latest = SlotSnapshot.empty
    private var watcher: SlotWatcher?
    private var refreshing = false
    private var dirty = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var reportedUnusable = false
    /// How many times an unusable store was logged (tests).
    private(set) var unusableReports = 0
    private(set) var shuttingDown = false
    private let beforeArming: (@Sendable () -> Void)?
    /// `subscribe` calls still reading the store: they keep the watch alive like a subscriber.
    private var joining = 0

    /// - Parameter signal: `kill(2)`-like: returns 0 or the errno (tests record instead of signalling).
    /// - Parameter beforeArming: tests: runs on the watch queue before a watcher opens its first sources (a slow start).
    /// - Parameter environment: budgets and memory gate (`SlotStore.snapshot(environment:)`).
    init(
        store: SlotStore, sessions: StateStore, environment: [String: String] = SlotMonitor.storeEnvironment,
        signal: @escaping @Sendable (Int32, Int32) -> Int32 = { kill($0, $1) == 0 ? 0 : errno },
        pollInterval: Duration = .seconds(2), clock: any Clock<Duration> = ContinuousClock(), beforeArming: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            source: { Resolved(store: store, environment: environment) }, sessions: sessions, signal: signal, pollInterval: pollInterval, clock: clock, beforeArming: beforeArming
        )
    }

    private init(
        source: @escaping @Sendable () async -> Resolved, sessions: StateStore, signal: @escaping @Sendable (Int32, Int32) -> Int32,
        pollInterval: Duration, clock: any Clock<Duration> = ContinuousClock(), beforeArming: (@Sendable () -> Void)? = nil
    ) {
        self.source = source
        self.sessions = sessions
        self.signal = signal
        self.pollInterval = pollInterval
        self.clock = clock
        self.beforeArming = beforeArming
    }

    /// The store `XCSLOT_HOME` names in `environment` (like the `xcslot` CLI), else the default one; `environment` is read
    /// on the first `slots.*` request, never at startup; budgets and the memory gate read it too (the environment agents'
    /// xcslot runs under, not percolatord's launchd one).
    init(environment: @escaping @Sendable () async -> [String: String], sessions: StateStore) {
        self.init(
            source: {
                let environment = await environment()
                return Resolved(store: await SlotMonitor.resolveStore { environment }, environment: environment)
            },
            sessions: sessions, signal: { kill($0, $1) == 0 ? 0 : errno }, pollInterval: .seconds(2)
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

    /// The `worktree` of every ticket running or waiting, as written, and whether it runs; nil when the store can't be
    /// read (#801: a disposable sweep then skips rather than guess). Read on `io` like every store call.
    func ticketWorktrees() async -> [TicketPlace]? {
        let resolved = await resolved()
        let store = resolved.store, environment = resolved.environment
        return try? await onIO {
            try store.snapshot(environment: environment).pools.flatMap { pool in
                pool.running.map { TicketPlace(worktree: $0.worktree, running: true) }
                    + pool.waiting.map { TicketPlace(worktree: $0.worktree, running: false) }
            }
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

    // MARK: Subscribe

    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        let (stream, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        guard !shuttingDown else {
            continuation.finish()
            return (latest, stream)
        }
        // Until registered this call holds the watch (`drop`): the last subscriber leaving meanwhile must not stop it.
        joining += 1
        let root = await resolvedStore().root
        startWatching(root)
        // The sources open on the watch queue. Read only once they are armed: a change between the read and a later
        // arming would raise no event and wait for the poll (#615).
        await watcher?.armed()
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

    /// Whether the store is being watched (tests).
    var isWatching: Bool { watcher != nil }

    func shutdown() {
        shuttingDown = true
        timelineFollows.stopAll()
        watcher?.stop()
        watcher = nil
        let ending = subscribers.values
        subscribers = [:]
        for continuation in ending { continuation.finish() }
    }

    private func startWatching(_ root: URL) {
        guard watcher == nil, !shuttingDown else { return }
        watcher = SlotWatcher(root: root, interval: pollInterval, beforeArming: beforeArming) { [weak self] in
            Task { await self?.changed() }
        }
    }

    private func drop(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) != nil, subscribers.isEmpty, joining == 0 else { return }
        watcher?.stop()
        watcher = nil
    }

    private func changed() async {
        guard watcher != nil, !subscribers.isEmpty else { return }
        await refresh()
    }

    // MARK: Refresh

    /// Reads the store (on `io`) and publishes it. Calls during a read wait for a read that starts after them.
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
        let state = await sessions.snapshot
        let resolved = await resolved()
        let store = resolved.store, environment = resolved.environment
        do {
            let mapped = try await onIO {
                SlotSessionMapper.map(try store.snapshot(environment: environment), sessions: state.sessions, projects: state.projects)
            }
            reportedUnusable = false
            return mapped
        } catch {
            if !reportedUnusable {
                Self.logger.error("xcslot store at \(store.root.path, privacy: .public) unusable: \(String(describing: error), privacy: .public)")
                reportedUnusable = true
                unusableReports += 1
            }
            return SlotSnapshot(revision: 0, pools: [], jobs: [])
        }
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
        let until = Date().addingTimeInterval(TimeInterval(min(minutes, Self.maxPriorityMinutes) * 60))
        let store = await resolvedStore()
        let state = await sessions.snapshot
        do {
            // realpath on `io` too: the filesystem may be slow. Sessions nested inside this one's root (a project root's
            // worktrees) own their jobs (`SlotSessionMapper`), so their jobs don't ride on this priority; nor do queued jobs
            // of other checkouts inside it (an outside tool's worktrees), which map to no enclosing session.
            try await onIO {
                let root = workspace.canonicalized.path
                let queued = ((try? store.snapshot())?.pools ?? []).flatMap { $0.running + $0.waiting }.map(\.worktree)
                let nested = SlotSessionMapper.nestedRoots(
                    under: root, sessions: state.sessions, projects: state.projects, queued: queued
                )
                try store.setPriority(worktree: root, until: until, exclude: nested)
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't write the slot priority: \(error)")
        }
        if !subscribers.isEmpty { await refresh() }
    }

    /// Writes `pool`'s machine-wide budget (`PoolConfig.setBudget`) on `io`, then refreshes subscribers so it shows.
    func setBudget(pool: String, budget: Int) async throws {
        let store = await resolvedStore()
        try await onIO { try store.setBudget(pool: pool, budget: budget) }
        if !subscribers.isEmpty { await refresh() }
    }

    /// `xcode`, `vm` and every pool the store holds (an unreadable store adds none).
    func poolNames() async -> Set<String> {
        let store = await resolvedStore()
        let listed = (try? await onIO { try store.snapshot().pools.map(\.name) }) ?? []
        return Set(listed).union([PoolConfig.xcodePool, PoolConfig.vmPool])
    }

    private enum CancelOutcome: Sendable {
        case signalled, gone
        case failed(Int32)
    }

    func cancel(_ params: SlotCancelParams) async throws {
        guard let (pool, seq) = Self.parseJobID(params.jobID) else {
            throw ProtocolError(code: .invalidRequest, message: "Malformed job id \(params.jobID)")
        }
        let store = await resolvedStore(), signal = signal
        let outcome: CancelOutcome
        do {
            // The fresh snapshot re-validates the ticket (still live, same pid from its file name) right before the signal,
            // so a finished job's recycled pid is never signalled.
            outcome = try await onIO {
                let live = try store.snapshot().pools.first { $0.name == pool }.map { $0.running + $0.waiting } ?? []
                guard let ticket = live.first(where: { $0.seq == seq }), ticket.pid > 1 else { return .gone }
                let result = signal(ticket.pid, SIGTERM)
                return result == 0 ? .signalled : result == ESRCH ? .gone : .failed(result)
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't read the slot queue: \(error)")
        }
        switch outcome {
        case .signalled:
            if !subscribers.isEmpty { await refresh() }
        case .gone:
            throw ProtocolError(code: .notFound, message: "No live job \(params.jobID)")
        case .failed(let code):
            throw ProtocolError(code: .internalError, message: "Couldn't signal job \(params.jobID): \(String(cString: strerror(code)))")
        }
    }

    /// `<pool>:<seq>`.
    static func parseJobID(_ id: String) -> (pool: String, seq: UInt64)? {
        guard let colon = id.lastIndex(of: ":") else { return nil }
        let pool = String(id[..<colon])
        let digits = id[id.index(after: colon)...]
        guard !pool.isEmpty, !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let seq = UInt64(digits) else { return nil }
        return (pool, seq)
    }
}

/// Vnode sources on `<root>/pools` and each pool directory and its `tickets/` (re-armed as they appear or are replaced),
/// plus a poll timer (a crashed holder changes no directory entry; session changes need a re-map). Every source and the
/// state below live on `queue`.
final class SlotWatcher: @unchecked Sendable {
    private let root: URL
    private let queue = DispatchQueue(label: "percolator.slots.watch")
    private let onChange: @Sendable () -> Void
    private var sources: [String: any DispatchSourceFileSystemObject] = [:]
    private var timer: (any DispatchSourceTimer)?
    private var stopped = false

    init(root: URL, interval: Duration, beforeArming: (@Sendable () -> Void)? = nil, onChange: @escaping @Sendable () -> Void) {
        self.root = root
        self.onChange = onChange
        queue.async { [self] in
            guard !stopped else { return }
            beforeArming?()
            rearm()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let tick = DispatchTimeInterval.milliseconds(max(1, Int(interval / .milliseconds(1))))
            timer.schedule(deadline: .now() + tick, repeating: tick)
            timer.setEventHandler { [weak self] in
                guard let self, !stopped else { return }
                rearm()
                onChange()
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Returns once the directories that existed at `init` are watched (or the watcher was stopped): `queue` is serial,
    /// so this runs after the arming block.
    func armed() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            timer?.cancel()
            timer = nil
            for source in sources.values { source.cancel() }
            sources = [:]
        }
    }

    /// Opens a source for every watched directory that exists and has none yet.
    private func rearm() {
        let pools = root.appending(path: "pools", directoryHint: .isDirectory)
        var paths = [pools.path]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pools.path)) ?? []
        for name in names where !name.hasPrefix(".") {
            let pool = pools.appending(path: name, directoryHint: .isDirectory)
            paths.append(pool.path)
            paths.append(pool.appending(path: "tickets", directoryHint: .isDirectory).path)
        }
        for path in paths where sources[path] == nil {
            let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source, !stopped else { return }
                if !source.data.isDisjoint(with: [.rename, .delete]) {
                    // The directory went away or moved: watch whatever takes its place.
                    source.cancel()
                    sources[path] = nil
                }
                rearm()
                onChange()
            }
            source.setCancelHandler { _ = Darwin.close(fd) }
            source.resume()
            sources[path] = source
        }
    }
}

/// Where an xcslot ticket's build works (`SlotMonitor.ticketWorktrees`): a queued one (`running` false) hasn't started.
struct TicketPlace: Sendable, Hashable {
    var worktree: String
    var running: Bool
}
