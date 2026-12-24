import Darwin
import Foundation
import SlotsClient

/// The machine-wide queue on disk (spec §1 Store):
/// `<root>/config.json`, `<root>/sims.json`, `<root>/pools/<pool>/{.lock, seq, priority, tickets/<seq>-<pid>.json}`.
/// Every queue mutation, stale sweep and admission decision runs under the pool's `.lock` flock.
public struct SlotStore: Sendable {
    public let root: URL
    public let liveness: Liveness
    /// Run-time predictions for admission order (#752), re-read only when the history changes.
    let predictions = RunPredictionCache()

    public init(root: URL, liveness: Liveness = .flock) {
        self.root = root
        self.liveness = liveness
    }

    /// `$XCSLOT_HOME/v1`, else `<hostFolder>/v1`. Each Percolator home sets its own (ADR 0030).
    public static func defaultRoot(environment: [String: String]) -> URL {
        SlotsEnvironment.storeRoot(environment: environment)
    }

    /// `~/Library/Application Support/xcslot`: the default store's folder.
    public static var hostFolder: URL {
        SlotsEnvironment.defaultHostFolder
    }

    /// `root` is the default store (no `XCSLOT_HOME`), which every caller shared before ADR 0030.
    public static func isSharedDefault(_ root: URL) -> Bool {
        root.standardizedFileURL.path == defaultRoot(environment: [:]).standardizedFileURL.path
    }

    public var sims: SimRegistry { SimRegistry(root: root) }

    public var derivedData: DerivedDataRegistry { DerivedDataRegistry(root: root) }

    public var devices: DeviceStore { DeviceStore(root: root) }

    /// `<root>/config.json` (machine-wide pool budgets and "cores per build").
    public var configFile: URL { root.appending(path: "config.json") }

    /// Env (`XCSLOT_BUDGET` for `xcode`, `XCSLOT_VM_BUDGET` for `vm`) > `config.json` > default; never below 1.
    public func budget(pool: String, environment: [String: String]) -> Int {
        PoolConfig.budget(pool: pool, environment: environment, configFile: configFile, cores: PoolConfig.cores)
    }

    /// Writes `pool`'s machine-wide budget to `config.json` (`PoolConfig.setBudget`).
    public func setBudget(pool: String, budget: Int) throws {
        try PoolConfig.setBudget(pool: pool, budget: budget, configFile: configFile)
    }

    /// Env (`XCSLOT_CORES_PER_BUILD`) > `config.json` > default (#1299).
    public func coresPerBuild(environment: [String: String]) -> SlotsCoresPerBuild {
        PoolConfig.coresPerBuild(environment: environment, configFile: configFile)
    }

    public func setCoresPerBuild(_ setting: SlotsCoresPerBuild) throws {
        try PoolConfig.setCoresPerBuild(setting, configFile: configFile)
    }

    /// How far past `admittedAt + maxRun` a holder may be before a sweep treats it as stuck (its own watchdog gets this long).
    public static let overdueGrace: TimeInterval = 120

    /// What the sweep calls for an overdue holder: `kill(pid, SIGTERM)`, then SIGCONT (a holder stopped by job control
    /// or stuck in a stop still acts on it; its relay forwards the SIGTERM to the job's group).
    public static let terminateWithSIGTERM: Terminate = { pid in
        guard pid > 1 else { return }
        if Darwin.kill(pid, SIGTERM) == 0 { _ = Darwin.kill(pid, SIGCONT) }
    }

    /// Adds a waiting ticket for this process, locked for the returned `HeldTicket`'s life. `weight` below 1 counts as 1.
    /// `maxRun` (seconds) is stored for other sweeps; this sweep also reaps overdue holders (`reapOverdue`).
    /// Throws when the sweep does (unlistable tickets dir, failed lock probe): the CLI then fails open.
    public func enqueue(
        pool: String, weight: Int, identity: WorkspaceIdentity, label: String, command: [String], maxRun: Int? = nil, maxIdle: Int? = nil,
        cold: Bool? = nil, buildFolder: String? = nil, lendsPriority: Bool = false, now: Date = Date(),
        terminate: @escaping Terminate = SlotStore.terminateWithSIGTERM,
        grace: TimeInterval = SlotStore.overdueGrace
    ) throws -> HeldTicket {
        try PoolConfig.validate(pool)
        let tickets = ticketsDir(pool)
        try StoreFiles.createDirectory(tickets)
        return try FileLock.withLock(at: lockPath(pool)) {
            _ = try scan(pool, reaping: Reaping(now: now, grace: grace, terminate: terminate))  // also sweeps temps
            let seq = try nextSeq(pool)
            try StoreFiles.writeAtomically(Data("\(seq)\n".utf8), to: poolDir(pool).appending(path: "seq"))
            let pid = getpid()
            let commandHash = Ticket.commandHash(command)
            // A retry of a killed waiter keeps its place (#1008); never an age from the future.
            let place = takeAbandoned(pool, worktree: identity.worktree, commandHash: commandHash, now: now)
            let enqueuedAt = Date()
            let ticket = Ticket(
                seq: seq, pid: pid, pool: pool, weight: weight, project: identity.project, worktree: identity.worktree,
                label: label, command: Ticket.commandLine(command), enqueuedAt: place.map { min($0.enqueuedAt, enqueuedAt) } ?? enqueuedAt,
                maxRun: maxRun, maxIdle: maxIdle, cold: cold, buildFolder: buildFolder, orderSeq: place.map { min($0.lineSeq, seq) },
                commandHash: commandHash, writerStartedAt: QueueAPI.processStart(pid),
                lendsPriority: lendsPriority ? true : nil
            )
            let url = tickets.appending(path: Self.ticketName(seq: seq, pid: pid))
            let (data, onDisk) = try StoreCoding.encodeRoundTrip(ticket)
            let fd = try StoreFiles.writeLocked(data, to: url)
            return HeldTicket(store: self, url: url, fd: fd, ticket: onDisk)
        }
    }

    /// Under the pool lock: SIGTERMs (via `terminate`) and deletes every live ticket past `admittedAt + maxRun + grace` whose
    /// heartbeat (file ctime) is also older than `grace`;
    /// returns them. `enqueue` and `tryAdmit` do this as part of their sweep; `snapshot()` never does.
    public func reapOverdue(
        pool: String,
        now: Date = Date(),
        terminate: @escaping Terminate = SlotStore.terminateWithSIGTERM,
        grace: TimeInterval = SlotStore.overdueGrace
    ) throws -> [Ticket] {
        try PoolConfig.validate(pool)
        return try FileLock.withLock(at: lockPath(pool)) {
            try scan(pool, reaping: Reaping(now: now, grace: grace, terminate: terminate)).reaped
        }
    }

    /// Every pool directory with a valid name, ordered by `PoolRank`; stale tickets are deleted on the way. Never creates files. Budgets use
    /// `environment` (default this process's); an expired priority is reported as nil. `memory` = the gate's level by
    /// `environment` and `readPressure` (`MemoryGate.gatingLevel`; read once: every pool sees one level).
    public func snapshot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        readPressure: () -> Int32? = MemoryGate.kernelLevel,
        buildLock: (String) -> Int32? = BuildLock.holder
    ) throws -> StoreSnapshot {
        let kernel = readPressure()
        var scanned: [(name: String, live: [Ticket], priority: Priority?)] = []
        for name in try poolNames() {
            // Read-only: never creates `.lock`, and never sweeps without it (a sweep belongs under the lock: enqueue's
            // temp file is unlocked between its O_EXCL create and flock). No lock yet (enqueue hasn't made it, or the pool
            // is being deleted) → the pool is reported empty if its dir exists, skipped if gone.
            let locked = try FileLock.withExistingLock(at: lockPath(name)) { (try scan(name), readPriority(name)) }
            let (live, priority): ([Ticket], Priority?)
            if let locked {
                (live, priority) = locked
            } else {
                guard FileManager.default.fileExists(atPath: poolDir(name).path) else { continue }
                (live, priority) = ([], nil)
            }
            scanned.append((name, live, priority))
        }
        // The history only when some pool's order depends on it (the daemon polls this; each run end changes the file).
        let now = Date()
        let lenders = scanned.flatMap { Self.lenders($0.live, pool: $0.name) }
        let needed = scanned.contains {
            Admission.needsPrediction(
                $0.live.filter { $0.admittedAt == nil }, priority: $0.priority, now: now, lent: PriorityLender.worktrees(lenders, in: $0.name)
            )
        }
        let predicted = needed ? predictions.prediction(history) : .none
        let pools = scanned.map { name, live, priority in
            let active = priority.flatMap { $0.isActive(now: now) ? $0 : nil }
            let running = Admission.holders(live), waiting = live.filter { $0.admittedAt == nil }
            let lent = lenders.filter { lender in
                lender.pool != name && waiting.contains { Admission.isLifted($0, lent: [lender.worktree]) }
            }
            // No pool lock held here: probes never run under one (#1009).
            let outside = Self.outsideHolds(Self.probedFolders(waiting: waiting, running: running), probe: buildLock)
            return StoreSnapshot.Pool(
                name: name, budget: budget(pool: name, environment: environment), running: running,
                waiting: Admission.order(waiting, priority: active, now: now, predicted: predicted, lent: Set(lent.map(\.worktree))),
                priority: active, memory: MemoryGate.gatingLevel(pool: name, environment: environment) { kernel },
                outsideHolds: outside.isEmpty ? nil : outside,
                coresPerBuild: name == PoolConfig.xcodePool ? coresPerBuild(environment: environment) : nil,
                lenders: lent.isEmpty ? nil : lent
            )
        }
        // No `devices` here: probing device locks can delay an acquirer, and the daemon refreshes this often
        // (`xcslot status` adds `devices.snapshot()`).
        return StoreSnapshot(pools: pools)
    }

    /// Running tickets that lend their worktree priority (`run --prioritize-worktree`, #1561), in every pool that may
    /// (`PoolConfig.canLendPriority`). Read-only and without those pools' locks: a ticket is locked before its rename, so
    /// an unlocked one is dead. Fails open: what can't be read or probed lends nothing.
    func lenders() -> [PriorityLender] {
        ((try? poolNames()) ?? []).filter(PoolConfig.canLendPriority).flatMap { pool -> [PriorityLender] in
            let dir = ticketsDir(pool)
            let live = ((try? StoreFiles.list(dir)) ?? []).compactMap { name -> Ticket? in
                guard let (_, pid) = Self.parseTicketName(name) else { return nil }
                let url = dir.appending(path: name)
                guard let data = StoreFiles.read(url, limit: StoreFiles.maxTicketBytes),
                      let ticket = try? StoreCoding.decoder().decode(Ticket.self, from: data), ticket.lendsPriority == true,
                      (try? liveness.isLive(path: url.path, pid: pid)) == true else { return nil }
                return ticket
            }
            return Self.lenders(live, pool: pool)
        }
    }

    static func lenders(_ live: [Ticket], pool: String) -> [PriorityLender] {
        guard PoolConfig.canLendPriority(pool) else { return [] }
        return live.filter { $0.admittedAt != nil && $0.lendsPriority == true && !$0.worktree.isEmpty }
            .map { PriorityLender(pool: pool, worktree: $0.worktree) }
    }

    /// The folders to ask `BuildLock` about: waiting tickets' ones that no running ticket owns.
    static func probedFolders(waiting: [Ticket], running: [Ticket]) -> Set<String> {
        Set(waiting.compactMap(\.buildFolder)).subtracting(Admission.folders(running))
    }

    /// The `folders` an outside build holds: folder -> pid.
    static func outsideHolds(_ folders: Set<String>, probe: (String) -> Int32?) -> [String: Int32] {
        folders.reduce(into: [:]) { holds, folder in holds[folder] = probe(folder) }
    }

    /// Writes `priority` in every existing pool and in `xcode` (created if missing); `exclude` = nested worktrees left out.
    public func setPriority(worktree: String, until: Date, exclude: [String] = []) throws {
        let data = try StoreCoding.encoder().encode(Priority(worktree: worktree, until: until, exclude: exclude))
        for pool in Set(try poolNames() + [PoolConfig.xcodePool]) {
            try StoreFiles.createDirectory(poolDir(pool))
            try FileLock.withLock(at: lockPath(pool)) { try StoreFiles.writeAtomically(data, to: priorityURL(pool)) }
        }
    }

    public func clearPriority() throws {
        for pool in try poolNames() {
            try FileLock.withLock(at: lockPath(pool)) {
                if Darwin.unlink(priorityURL(pool).path) != 0, errno != ENOENT { throw SlotError.system("unlink priority", errno) }
            }
        }
    }

    // MARK: - Layout

    var poolsDir: URL { root.appending(path: "pools", directoryHint: .isDirectory) }
    func poolDir(_ pool: String) -> URL { poolsDir.appending(path: pool, directoryHint: .isDirectory) }
    func ticketsDir(_ pool: String) -> URL { poolDir(pool).appending(path: "tickets", directoryHint: .isDirectory) }
    func lockPath(_ pool: String) -> String { poolDir(pool).appending(path: ".lock").path }
    func priorityURL(_ pool: String) -> URL { poolDir(pool).appending(path: "priority") }
    func abandonedDir(_ pool: String) -> URL { poolDir(pool).appending(path: AbandonedWait.directoryName, directoryHint: .isDirectory) }

    static func ticketName(seq: UInt64, pid: Int32) -> String { "\(seq)-\(pid).json" }

    /// `(seq, pid)` from `<seq>-<pid>.json`, nil for any other name.
    static func parseTicketName(_ name: String) -> (seq: UInt64, pid: Int32)? {
        guard name.hasSuffix(".json") else { return nil }
        let parts = name.dropLast(5).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
              let seq = UInt64(parts[0]), let pid = Int32(parts[1]) else { return nil }
        return (seq, pid)
    }

    /// Valid pool directory names, ordered by `PoolRank`.
    func poolNames() throws -> [String] {
        try StoreFiles.list(poolsDir).filter { name in
            var isDirectory: ObjCBool = false
            return PoolConfig.isValidPoolName(name)
                && FileManager.default.fileExists(atPath: poolDir(name).path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        .sorted { PoolRank.rank($0) < PoolRank.rank($1) }
    }

    // MARK: - Under the pool lock

    /// `max(seq file, highest ticket seq) + 1`, so a lost or corrupt `seq` file never reuses a live seq. Throws
    /// `seqExhausted` at `UInt64.max` rather than reuse one, and when the tickets dir can't be listed.
    func nextSeq(_ pool: String) throws -> UInt64 {
        let stored = StoreFiles.read(poolDir(pool).appending(path: "seq"), limit: 64)
            .flatMap { UInt64(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let highest = try StoreFiles.list(ticketsDir(pool)).compactMap { Self.parseTicketName($0)?.seq }.max() ?? 0
        let current = max(stored, highest)
        guard current < .max else { throw SlotError.seqExhausted(pool) }
        return current + 1
    }

    /// Live tickets of `pool`; deletes stale ones and unlocked temp leftovers (in `tickets/` and the pool dir).
    /// Unparsable but live → running weight 1 labelled `unknown`; unparsable and dead → deleted. The directory decides
    /// `pool`, the file name `seq`/`pid`. An unlistable directory or a failed lock probe throws.
    func scan(_ pool: String) throws -> [Ticket] { try scan(pool, reaping: nil).live }

    /// `scan` that, with `reaping`, also terminates and deletes overdue live holders (returned in `reaped`). A dead
    /// owner is already gone by liveness and is never signalled (its pid may be reused). Running tickets get
    /// `lastActivityAt` = file mtime (`modificationDate`, a test seam; a failed stat leaves it nil and keeps the ticket).
    /// `isLive` replaces `liveness` (test seam).
    func scan(
        _ pool: String,
        reaping: Reaping?,
        modificationDate: (String) -> Date? = SlotStore.modificationDate,
        changeDate: (String) -> Date? = SlotStore.changeDate,
        isLive: ((String, Int32) throws -> Bool)? = nil
    ) throws -> (live: [Ticket], reaped: [Ticket]) {
        try StoreFiles.sweepTemps(in: poolDir(pool))
        let dir = ticketsDir(pool)
        var live: [Ticket] = []
        var reaped: [Ticket] = []
        for name in try StoreFiles.list(dir) {
            let path = dir.appending(path: name).path
            if name.hasPrefix(StoreFiles.tempPrefix) {
                // A writer holds its temp file locked until the rename; an unlocked one is a crashed writer's leftover.
                if try !Liveness.flock.isLive(path: path, pid: 0) { _ = Darwin.unlink(path) }
                continue
            }
            guard let (seq, pid) = Self.parseTicketName(name) else { continue }
            let decoded = StoreFiles.read(URL(fileURLWithPath: path), limit: StoreFiles.maxTicketBytes)
                .flatMap { try? StoreCoding.decoder().decode(Ticket.self, from: $0) }
            guard try isLive?(path, pid) ?? liveness.isLive(path: path, pid: pid) else {
                // A waiter killed while queued (#1008): a mutating sweep records its place for a retry; a read-only one
                // (`snapshot()`, no `reaping`) leaves the file for that sweep and reports nothing. Only when this sweep
                // deleted it: `release` unlinks without the pool lock, and a released ticket keeps no place.
                let waiter = decoded.flatMap { $0.admittedAt == nil ? $0 : nil }
                if waiter != nil, reaping == nil { continue }
                if Darwin.unlink(path) == 0, var waiter, let reaping {
                    waiter.seq = seq
                    recordAbandoned(waiter, pool: pool, now: reaping.now)
                }
                continue
            }
            if var ticket = decoded {
                ticket.seq = seq
                ticket.pid = pid
                ticket.pool = pool
                ticket.lastActivityAt = ticket.admittedAt == nil ? nil : modificationDate(path)
                if let reaping, let admittedAt = ticket.admittedAt, let maxRun = ticket.maxRun,
                   reaping.now > admittedAt.addingTimeInterval(Double(maxRun) + reaping.grace),
                   // Wall-clock overdue is not enough: a holder that slept with the machine or whose job is stopped still
                   // heartbeats (ctime); only a holder silent for the grace is stuck. No ctime (stat failed) = no heartbeat.
                   changeDate(path).map({ reaping.now.timeIntervalSince($0) > reaping.grace }) ?? true {
                    reaping.terminate(pid)
                    _ = Darwin.unlink(path)
                    reaped.append(ticket)
                    continue
                }
                live.append(ticket)
            } else {
                let modified = Self.modificationDate(path) ?? Date()
                live.append(Ticket(
                    seq: seq, pid: pid, pool: pool, weight: 1, project: "", worktree: "", label: "unknown", command: "",
                    enqueuedAt: modified, admittedAt: modified, lastActivityAt: modified
                ))
            }
        }
        return (live, reaped)
    }

    /// Records the place `ticket` (a waiter, never admitted) leaves at `now`, keeping an older one of the same command.
    /// Under the pool lock. Best effort: a failed write only costs a retry its place.
    func recordAbandoned(_ ticket: Ticket, pool: String, now: Date) {
        guard let commandHash = ticket.commandHash, let name = AbandonedWait.fileName(for: ticket) else { return }
        let dir = abandonedDir(pool)
        let url = dir.appending(path: name)
        let existing = StoreFiles.read(url, limit: AbandonedWait.maxBytes)
            .flatMap { try? StoreCoding.decoder().decode(AbandonedWait.self, from: $0) }
        let place = AbandonedWait.left(by: ticket, commandHash: commandHash, now: now, existing: existing)
        guard let data = try? StoreCoding.encoder().encode(place) else { return }
        try? StoreFiles.createDirectory(dir)
        try? StoreFiles.writeAtomically(data, to: url)
    }

    /// Under the pool lock: the unexpired place a waiter of `commandHash` in `worktree` left (deleted: one use), if any.
    /// Also deletes expired, unreadable and foreign files and unlocked temps (the dir is only ever touched here and in
    /// `recordAbandoned`). Best effort, like `recordAbandoned`.
    func takeAbandoned(_ pool: String, worktree: String, commandHash: String, now: Date) -> AbandonedWait? {
        let dir = abandonedDir(pool)
        guard let names = try? StoreFiles.list(dir), !names.isEmpty else { return nil }
        try? StoreFiles.sweepTemps(in: dir)
        let own = AbandonedWait.fileName(worktree: worktree, commandHash: commandHash)
        var taken: AbandonedWait?
        for name in names where !name.hasPrefix(StoreFiles.tempPrefix) {
            let url = dir.appending(path: name)
            let place = StoreFiles.read(url, limit: AbandonedWait.maxBytes)
                .flatMap { try? StoreCoding.decoder().decode(AbandonedWait.self, from: $0) }
            guard let place, !place.isExpired(now: now) else {
                _ = Darwin.unlink(url.path)
                continue
            }
            if name == own, place.matches(worktree: worktree, commandHash: commandHash) {
                taken = place
                _ = Darwin.unlink(url.path)
            }
        }
        return taken
    }

    /// The file's ctime: the holder's heartbeat (`HeldTicket.heartbeat`), which no reader can disturb.
    static func changeDate(_ path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9)
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    }

    func readPriority(_ pool: String) -> Priority? {
        StoreFiles.read(priorityURL(pool), limit: StoreFiles.maxConfigBytes)
            .flatMap { try? StoreCoding.decoder().decode(Priority.self, from: $0) }
    }
}

/// Called for an overdue holder's pid (default `kill(pid, SIGTERM)`).
public typealias Terminate = @Sendable (pid_t) -> Void

/// Parameters of an overdue-holder sweep: injectable clock, grace and terminate for tests.
struct Reaping {
    var now: Date
    var grace: TimeInterval
    var terminate: Terminate
}
