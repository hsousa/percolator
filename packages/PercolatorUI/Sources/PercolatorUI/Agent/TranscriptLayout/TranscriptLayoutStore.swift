import Foundation
import PercolatorProtocol
import Synchronization

/// One agent's transcript layouts (ADR 0014), kept with its warm `AgentSession` (`TranscriptLayoutStores` in
/// `HostScope`). Rows are laid out off main, in parallel, newest first (a pinned open shows the bottom first), and land
/// on main one by one. One layout per (row, context): two windows at two widths each keep theirs, up to `maxContexts`
/// contexts (the least recently asked goes first, never one a live window is on). A result for an older version than
/// the newest asked is dropped; a row whose version changes lays out again, its unchanged pieces from the piece cache.
@MainActor final class TranscriptLayoutStore {
    /// Lays out one row off main: (row, version, context, piece cache) -> layout.
    typealias Build = @Sendable (TranscriptRow, Int, TranscriptLayoutContext, TranscriptPieceCache) async -> RowLayout
    /// Lays out one row for `layOutNow`, synchronously on another core (a test gates it to place a build before or after
    /// main stops waiting).
    typealias NowLayout = @Sendable (TranscriptRow, Int, TranscriptLayoutContext, TranscriptPieceCache) -> RowLayout
    /// Starts one `layOutNow` build on another thread: the global queue; tests give each build its own thread, so a
    /// global pool other tests hold up can't make main wait out its budget (#1505).
    typealias NowStart = @Sendable (@escaping @Sendable () -> Void) -> Void

    static let globalStart: NowStart = { work in DispatchQueue.global(qos: .userInteractive).async(execute: work) }

    /// Contexts kept at once: a window or two, plus the width a resize leaves behind.
    static let maxContexts = 3
    /// Pieces kept before the first sweep of pieces no kept row uses.
    static let minSweepCount = 64

    private struct Slot: Hashable, Sendable {
        let id: String
        let context: TranscriptLayoutContext
    }

    private struct Job: Sendable {
        let row: TranscriptRow
        let slot: Slot
        let version: Int
    }

    private struct JobKey: Hashable {
        let slot: Slot
        let version: Int
    }

    private struct Entry {
        let version: Int
        let layout: RowLayout
    }

    private let build: Build
    /// The built-in builder runs on main too (`layOutNow`); off when a test injects its own `build`.
    private let buildNow: Bool
    private let nowLayout: NowLayout
    private let nowStart: NowStart
    private let maxConcurrent: Int
    private let pieces = TranscriptPieceCache()
    private var entries: [Slot: Entry] = [:]
    /// The newest version asked for each slot not laid out at it yet.
    private var wanted: [Slot: Int] = [:]
    /// Jobs not started, next first.
    private var queue: [Job] = []
    /// Who to tell when each wanted slot lands: per requester (a window's transcript), its newest callback.
    private var landed: [Slot: [ObjectIdentifier: @MainActor (String) -> Void]] = [:]
    /// Contexts asked for, least recently first.
    private var contexts: [TranscriptLayoutContext] = []
    private struct Holder {
        weak var owner: AnyObject?
        let contexts: [TranscriptLayoutContext]
    }
    /// Each live requester's current contexts (two while a divider drag steps some of its rows): never evicted.
    private var holders: [ObjectIdentifier: Holder] = [:]
    private struct Shown {
        weak var owner: AnyObject?
        let ids: Set<String>
    }
    /// The rows each live requester last said it shows (`retain(ids:for:)`).
    private var shown: [ObjectIdentifier: Shown] = [:]
    private var running = 0
    /// Builds started and not finished.
    private var inFlight = Set<JobKey>()
    /// Rows a `layOutNow` build is laying out (any context), and each one's newest ask made meanwhile.
    private var buildingNow = Set<String>()
    private var deferredNow: [String: Job] = [:]
    private var sweepAt = minSweepCount
    private(set) var isClosed = false

    /// Rows laid out (including results dropped as stale).
    private(set) var rowBuilds = 0
    /// Rows `layOutNow` started (done within its budget or landing after it).
    private(set) var nowStarts = 0
    /// Pieces laid out.
    var pieceBuilds: Int { pieces.builds }
    /// Pieces kept.
    var pieceCount: Int { pieces.count }
    /// Streaming replies' parsers kept.
    var streamCount: Int { pieces.streamCount }
    /// Nothing queued or laying out.
    var isIdle: Bool { queue.isEmpty && running == 0 && buildingNow.isEmpty }

    /// Requests wait instead of starting until this is cleared (a test looks at what a superseded request does).
    var holdsBuilds = false {
        didSet { if !holdsBuilds { pump() } }
    }

    init(maxConcurrent: Int = ProcessInfo.processInfo.activeProcessorCount, build: Build? = nil,
         nowLayout: NowLayout? = nil, nowStart: @escaping NowStart = TranscriptLayoutStore.globalStart) {
        self.nowStart = nowStart
        self.nowLayout = nowLayout ?? { row, version, context, pieces in
            TranscriptLayoutBuilder.layout(row, version: version, context: context, pieces: pieces)
        }
        self.maxConcurrent = max(1, maxConcurrent)
        self.build = build ?? { row, version, context, pieces in
            TranscriptLayoutBuilder.layout(row, version: version, context: context, pieces: pieces)
        }
        buildNow = build == nil || nowLayout != nil
    }

    /// Lays out `rows` not laid out at their content in `context` now (a resize step: the rows in view take the new
    /// width in the frame that shows it): all at once on other cores, main waiting at most `budget`. Those done by then
    /// are in the store on return (their ids returned; `requester` isn't told, other waiters are); the rest land as a
    /// build does (`landed`), after the step. A row still laying out for an earlier step (a slow row) isn't started
    /// again: its newest ask starts once that build ends (one build per row at a time, none piling up on the cores).
    /// Nothing with an injected `build` (tests): that only lays out by `request`.
    @discardableResult
    func layOutNow(_ rows: [(TranscriptRow, Int)], in context: TranscriptLayoutContext, for requester: AnyObject? = nil,
                   budget: Duration, landed: @escaping @MainActor (String) -> Void) -> Set<String> {
        layOutNow([(context, rows)], for: requester, budget: budget, landed: landed)
    }

    /// Rows in each its context, all under one budget.
    typealias RowsInContext = (context: TranscriptLayoutContext, rows: [(TranscriptRow, Int)])

    @discardableResult
    func layOutNow(_ groups: [RowsInContext], for requester: AnyObject? = nil, budget: Duration,
                   landed: @escaping @MainActor (String) -> Void) -> Set<String> {
        guard !isClosed, buildNow else { return [] }
        let key = requester.map(ObjectIdentifier.init) ?? ObjectIdentifier(Self.self)
        use(groups.map(\.context), by: requester)
        var jobs: [Job] = []
        for (context, row, version) in groups.flatMap({ group in group.rows.map { (group.context, $0.0, $0.1) } }) {
            let slot = Slot(id: row.id, context: context)
            guard entries[slot]?.version != version else { continue }
            self.landed[slot, default: [:]][key] = landed
            wanted[slot] = version
            let job = JobKey(slot: slot, version: version)
            if inFlight.contains(job) { continue }  // that build lands it
            queue.removeAll { $0.slot == slot }  // queued (this version or another): this build replaces it
            let next = Job(row: row, slot: slot, version: version)
            if buildingNow.contains(row.id) {
                deferredNow[row.id] = next
            } else {
                jobs.append(next)
            }
        }
        guard !jobs.isEmpty else { return [] }
        nowStarts += jobs.count
        let done = startNow(jobs, waiting: budget)
        var built = Set<String>()
        for (job, layout) in done where builtNow(job, layout, skipping: key) {
            built.insert(job.slot.id)
        }
        sweepIfDue()
        return built
    }

    /// Starts `jobs` on other cores and waits up to `budget`: returns the layouts done by then; later ones land by
    /// themselves (`builtNow`).
    private func startNow(_ jobs: [Job], waiting budget: Duration) -> [(Job, RowLayout)] {
        for job in jobs {
            buildingNow.insert(job.slot.id)
            inFlight.insert(JobKey(slot: job.slot, version: job.version))
        }
        // Each build stores its layout; once main stopped waiting (`claimed`), a later one lands by itself.
        let state = Mutex((claimed: false, done: [Int: RowLayout]()))
        let group = DispatchGroup()
        let pieces = pieces, nowLayout = nowLayout
        for (index, job) in jobs.enumerated() {
            group.enter()
            nowStart { [weak self] in
                let layout = nowLayout(job.row, job.version, job.slot.context, pieces)
                let late = state.withLock { state in
                    if !state.claimed { state.done[index] = layout }
                    return state.claimed
                }
                group.leave()
                if late { Task { @MainActor in self?.builtNow(job, layout, skipping: nil) } }
            }
        }
        if budget > .zero { _ = group.wait(timeout: .now() + .nanoseconds(Int(budget / .nanoseconds(1)))) }
        let done = state.withLock { state in
            state.claimed = true
            return state.done
        }
        return done.map { (jobs[$0.key], $0.value) }
    }

    /// A `layOutNow` build ended: kept if still wanted, waiters told (but `skipping`); the row's deferred ask, if still
    /// wanted, starts. Returns whether it was kept.
    @discardableResult
    private func builtNow(_ job: Job, _ layout: RowLayout, skipping: ObjectIdentifier?) -> Bool {
        inFlight.remove(JobKey(slot: job.slot, version: job.version))
        buildingNow.remove(job.slot.id)
        rowBuilds += 1
        defer {
            if let next = deferredNow.removeValue(forKey: job.slot.id), !isClosed, wanted[next.slot] == next.version,
               !inFlight.contains(JobKey(slot: next.slot, version: next.version)) {
                for (late, layout) in startNow([next], waiting: .zero) { builtNow(late, layout, skipping: nil) }
            }
            sweepIfDue()
        }
        guard !isClosed, wanted[job.slot] == job.version else { return false }
        wanted[job.slot] = nil
        entries[job.slot] = Entry(version: job.version, layout: layout)
        var waiting = landed.removeValue(forKey: job.slot) ?? [:]
        if let skipping { waiting[skipping] = nil }
        for tell in waiting.values { tell(job.slot.id) }
        return true
    }

    /// `row`'s layout at its current content in `context`; nil while it lays out.
    func layout(for row: TranscriptRow, in context: TranscriptLayoutContext) -> RowLayout? {
        layout(id: row.id, version: Self.version(row), in: context)
    }

    /// Row `id`'s layout at `version` (its `TranscriptItem.contentVersion`, which a host already holds); nil: not laid
    /// out at it yet.
    func layout(id: String, version: Int, in context: TranscriptLayoutContext) -> RowLayout? {
        guard let entry = entries[Slot(id: id, context: context)], entry.version == version else { return nil }
        return entry.layout
    }

    /// Lays out every row of `rows` (top to bottom) not laid out at its content in `context`, newest first, ahead of
    /// anything an earlier request still has queued. `landed` gets each row id on main as its layout lands (rows already
    /// laid out are not re-delivered: read them with `layout(for:in:)`). Each `requester` (a transcript; nil: one shared)
    /// is told once per landing, through its newest callback: two windows asking for one row both learn it landed.
    func request(_ rows: [TranscriptRow], in context: TranscriptLayoutContext, for requester: AnyObject? = nil,
                 landed: @escaping @MainActor (String) -> Void) {
        request(rows.map { ($0, Self.version($0)) }, in: context, for: requester, landed: landed)
    }

    /// `request` with each row's `TranscriptItem.contentVersion`, which a host already holds: nothing hashed on main.
    func request(_ rows: [(TranscriptRow, Int)], in context: TranscriptLayoutContext, for requester: AnyObject? = nil,
                 landed: @escaping @MainActor (String) -> Void) {
        request([(context, rows)], for: requester, landed: landed)
    }

    /// `request` for rows in each its context.
    func request(_ groups: [RowsInContext], for requester: AnyObject? = nil, landed: @escaping @MainActor (String) -> Void) {
        guard !isClosed else { return }
        use(groups.map(\.context), by: requester)
        for group in groups { ask(group.rows, in: group.context, for: requester, landed: landed) }
    }

    private func ask(_ rows: [(TranscriptRow, Int)], in context: TranscriptLayoutContext, for requester: AnyObject?,
                     landed: @escaping @MainActor (String) -> Void) {
        let key = requester.map(ObjectIdentifier.init) ?? ObjectIdentifier(Self.self)
        var jobs: [Job] = []
        // Slots whose queued job (an older or newer version) no longer serves what is wanted.
        var superseded = Set<Slot>()
        for (row, version) in rows.reversed() {
            let slot = Slot(id: row.id, context: context)
            if entries[slot]?.version == version {
                // Back to what is laid out: a newer version still laying out must not land over it, unless another
                // requester (a window a step ahead) still waits for it.
                self.landed[slot]?[key] = nil
                if self.landed[slot]?.isEmpty ?? true {
                    self.landed[slot] = nil
                    if wanted.removeValue(forKey: slot) != nil { superseded.insert(slot) }
                }
                continue
            }
            self.landed[slot, default: [:]][key] = landed
            if wanted[slot] == version { continue }  // queued or laying out already
            if wanted[slot] != nil { superseded.insert(slot) }
            wanted[slot] = version
            // Still laying out at this version (asked, superseded, asked again): that build lands it.
            if inFlight.contains(JobKey(slot: slot, version: version)) { continue }
            jobs.append(Job(row: row, slot: slot, version: version))
        }
        let replaced = superseded.union(jobs.map(\.slot))
        if !replaced.isEmpty { queue.removeAll { replaced.contains($0.slot) } }
        guard !jobs.isEmpty else { return }
        queue = jobs + queue
        pump()
    }

    /// `requester` (a window's transcript) now shows only `ids`: rows no live requester shows go, their layouts and what
    /// they still have queued (two windows on one agent may show different rows: one has loaded earlier ones).
    func retain(ids: Set<String>, for requester: AnyObject) {
        shown = shown.filter { $0.value.owner != nil }
        shown[ObjectIdentifier(requester)] = Shown(owner: requester, ids: ids)
        let keep = shown.values.reduce(into: Set<String>()) { $0.formUnion($1.ids) }
        entries = entries.filter { keep.contains($0.key.id) }
        wanted = wanted.filter { keep.contains($0.key.id) }
        landed = landed.filter { keep.contains($0.key.id) }
        queue.removeAll { !keep.contains($0.slot.id) }
        deferredNow = deferredNow.filter { keep.contains($0.key) }
        pieces.retainStreams(streamingRows())
    }

    /// Stops laying out and forgets everything (the agent's session stopped): nothing lands after this.
    func close() {
        isClosed = true
        queue.removeAll()
        deferredNow.removeAll()
        wanted.removeAll()
        landed.removeAll()
        entries.removeAll()
        contexts.removeAll()
        holders.removeAll()
        shown.removeAll()
        pieces.retain([], rows: [])
    }

    private static func version(_ row: TranscriptRow) -> Int { TranscriptItem.row(row).contentVersion }

    /// `asked` become the most recently asked and `requester`'s current ones; past `maxContexts` the least recent
    /// context no live requester is on goes (a resize leaves its widths behind; a window still showing one keeps it).
    private func use(_ asked: [TranscriptLayoutContext], by requester: AnyObject?) {
        contexts.removeAll { asked.contains($0) }
        contexts += asked
        // Dead requesters first: a new object may reuse a dead one's identifier.
        holders = holders.filter { $0.value.owner != nil }
        if let requester { holders[ObjectIdentifier(requester)] = Holder(owner: requester, contexts: asked) }
        let held = Set(holders.values.flatMap(\.contexts))
        while contexts.count > Self.maxContexts, let index = contexts.firstIndex(where: { !held.contains($0) }) {
            let old = contexts.remove(at: index)
            entries = entries.filter { $0.key.context != old }
            wanted = wanted.filter { $0.key.context != old }
            landed = landed.filter { $0.key.context != old }
            queue.removeAll { $0.slot.context == old }
        }
    }

    /// Starts queued jobs up to `maxConcurrent`, each off main; each landing starts the next.
    private func pump() {
        while running < maxConcurrent, !holdsBuilds, !isClosed, !queue.isEmpty {
            let job = queue.removeFirst()
            running += 1
            inFlight.insert(JobKey(slot: job.slot, version: job.version))
            let build = build, pieces = pieces
            Task { [weak self] in
                let layout = await Self.run(build, job, pieces)
                self?.finished(job, layout)
            }
        }
    }

    @concurrent private nonisolated static func run(_ build: Build, _ job: Job, _ pieces: TranscriptPieceCache) async -> RowLayout {
        await build(job.row, job.version, job.slot.context, pieces)
    }

    private func finished(_ job: Job, _ layout: RowLayout) {
        running -= 1
        inFlight.remove(JobKey(slot: job.slot, version: job.version))
        rowBuilds += 1
        if !isClosed, wanted[job.slot] == job.version {  // else stale: a newer version was asked for, or none
            wanted[job.slot] = nil
            entries[job.slot] = Entry(version: job.version, layout: layout)
            for tell in landed.removeValue(forKey: job.slot)?.values ?? [:].values { tell(job.slot.id) }
        }
        pump()
        sweepIfDue()
    }

    /// Lets go of pieces no kept row uses (a replaced version's, an evicted context's) and parsers of rows not kept, once
    /// idle and the cache has grown to twice what the last sweep kept: amortized, never a scan per streamed chunk.
    private func sweepIfDue() {
        guard isIdle, !isClosed, pieces.count >= sweepAt else { return }
        var keep = Set<TranscriptPieceCache.Key>()
        for entry in entries.values { keep.formUnion(entry.layout.pieceKeys) }
        pieces.retain(keep, rows: streamingRows())
        sweepAt = max(Self.minSweepCount, keep.count * 2)
    }

    /// The streaming replies whose parsers stay: those kept layouts use (nested ones included), and rows still laying
    /// out (a first streamed version not landed yet).
    private func streamingRows() -> Set<String> {
        var rows = Set(wanted.keys.map(\.id))
        for entry in entries.values { rows.formUnion(entry.layout.streams) }
        return rows
    }

    // MARK: Test hooks

    /// Sweeps now, whatever the count.
    func sweepNow() {
        sweepAt = 0
        sweepIfDue()
    }
}

/// The layout stores of one host's agents (`HostScope.transcriptLayouts`): one per agent, made on first use, closed and
/// dropped when its session stops, the agent leaves the host, or the scope stops. Hosts look a store up per use
/// (`store(for:)`), never keep one: a dropped agent's next lookup starts a fresh store.
@MainActor final class TranscriptLayoutStores {
    private var stores: [AgentID: TranscriptLayoutStore] = [:]

    func store(for agent: AgentID) -> TranscriptLayoutStore {
        if let store = stores[agent] { return store }
        let store = TranscriptLayoutStore()
        stores[agent] = store
        return store
    }

    func existing(_ agent: AgentID) -> TranscriptLayoutStore? { stores[agent] }

    func drop(_ agent: AgentID) { stores.removeValue(forKey: agent)?.close() }

    /// Drops every store but `agents`'.
    func retain(_ agents: Set<AgentID>) {
        for agent in stores.keys where !agents.contains(agent) { drop(agent) }
    }

    func removeAll() { retain([]) }
}
