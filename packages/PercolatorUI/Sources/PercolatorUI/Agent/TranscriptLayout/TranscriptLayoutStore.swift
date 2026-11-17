import Foundation
import PercolatorProtocol

/// One agent's transcript layouts (ADR 0014), kept with its warm `AgentSession` (`TranscriptLayoutStores` in
/// `HostScope`). Rows are laid out off main, in parallel, newest first (a pinned open shows the bottom first), and land
/// on main one by one. One layout per (row, context): two windows at two widths each keep theirs, up to `maxContexts`
/// contexts (the least recently asked goes first, never one a live window is on). A result for an older version than
/// the newest asked is dropped; a row whose version changes lays out again, its unchanged pieces from the piece cache. A row that isn't custom drawn yet is
/// kept as "no layout", so it isn't built again either.
@MainActor final class TranscriptLayoutStore {
    /// Lays out one row off main: (row, version, context, piece cache) -> layout, nil = not custom drawn.
    typealias Build = @Sendable (TranscriptRow, Int, TranscriptLayoutContext, TranscriptPieceCache) async -> RowLayout?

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
        let layout: RowLayout?
    }

    private let build: Build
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
        let context: TranscriptLayoutContext
    }
    /// Each live requester's current context: never evicted.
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
    private var sweepAt = minSweepCount
    private(set) var isClosed = false

    /// Rows laid out (including results dropped as stale).
    private(set) var rowBuilds = 0
    /// Pieces laid out.
    var pieceBuilds: Int { pieces.builds }
    /// Pieces kept.
    var pieceCount: Int { pieces.count }
    /// Streaming replies' parsers kept.
    var streamCount: Int { pieces.streamCount }
    /// Nothing queued or laying out.
    var isIdle: Bool { queue.isEmpty && running == 0 }

    /// Requests wait instead of starting until this is cleared (a test looks at what a superseded request does).
    var holdsBuilds = false {
        didSet { if !holdsBuilds { pump() } }
    }

    init(maxConcurrent: Int = ProcessInfo.processInfo.activeProcessorCount, build: Build? = nil) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.build = build ?? { row, version, context, pieces in
            TranscriptLayoutBuilder.layout(row, version: version, context: context, pieces: pieces)
        }
    }

    /// `row`'s layout at its current content in `context`, if laid out; nil also while it lays out, or when it isn't
    /// custom drawn (`isResolved` tells those apart).
    func layout(for row: TranscriptRow, in context: TranscriptLayoutContext) -> RowLayout? {
        layout(id: row.id, version: Self.version(row), in: context)
    }

    /// Whether `row` at its current content in `context` has been laid out (with or without a layout).
    func isResolved(_ row: TranscriptRow, in context: TranscriptLayoutContext) -> Bool {
        resolution(id: row.id, version: Self.version(row), in: context) != nil
    }

    /// Row `id`'s layout at `version` (its `TranscriptItem.contentVersion`, which a host already holds).
    func layout(id: String, version: Int, in context: TranscriptLayoutContext) -> RowLayout? {
        resolution(id: id, version: version, in: context) ?? nil
    }

    /// Row `id` at `version` in `context`: nil = not laid out yet; `.some(nil)` = laid out, not custom drawn.
    func resolution(id: String, version: Int, in context: TranscriptLayoutContext) -> RowLayout?? {
        guard let entry = entries[Slot(id: id, context: context)], entry.version == version else { return nil }
        return .some(entry.layout)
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
        guard !isClosed else { return }
        let key = requester.map(ObjectIdentifier.init) ?? ObjectIdentifier(Self.self)
        use(context, by: requester)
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
        pieces.retainStreams(streamingRows())
    }

    /// Stops laying out and forgets everything (the agent's session stopped): nothing lands after this.
    func close() {
        isClosed = true
        queue.removeAll()
        wanted.removeAll()
        landed.removeAll()
        entries.removeAll()
        contexts.removeAll()
        holders.removeAll()
        shown.removeAll()
        pieces.retain([], rows: [])
    }

    private static func version(_ row: TranscriptRow) -> Int { TranscriptItem.row(row).contentVersion }

    /// `context` becomes the most recently asked and `requester`'s current one; past `maxContexts` the least recent
    /// context no live requester is on goes (a resize leaves its widths behind; a window still showing one keeps it).
    private func use(_ context: TranscriptLayoutContext, by requester: AnyObject?) {
        contexts.removeAll { $0 == context }
        contexts.append(context)
        // Dead requesters first: a new object may reuse a dead one's identifier.
        holders = holders.filter { $0.value.owner != nil }
        if let requester { holders[ObjectIdentifier(requester)] = Holder(owner: requester, context: context) }
        let held = Set(holders.values.map(\.context))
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

    @concurrent private nonisolated static func run(_ build: Build, _ job: Job, _ pieces: TranscriptPieceCache) async -> RowLayout? {
        await build(job.row, job.version, job.slot.context, pieces)
    }

    private func finished(_ job: Job, _ layout: RowLayout?) {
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
        for entry in entries.values { keep.formUnion(entry.layout?.pieceKeys ?? []) }
        pieces.retain(keep, rows: streamingRows())
        sweepAt = max(Self.minSweepCount, keep.count * 2)
    }

    /// The streaming replies whose parsers stay: those kept layouts use (nested ones included), and rows still laying
    /// out (a first streamed version not landed yet).
    private func streamingRows() -> Set<String> {
        var rows = Set(wanted.keys.map(\.id))
        for entry in entries.values { rows.formUnion(entry.layout?.streams ?? []) }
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
