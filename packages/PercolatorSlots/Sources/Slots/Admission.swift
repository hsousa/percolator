import Foundation

public enum AdmissionResult: Sendable, Equatable {
    case admitted
    /// `position` is 1-based (1 = head of the line); `holders` are the running tickets, oldest admission first.
    case waiting(position: Int, used: Int, budget: Int, holders: [Ticket])
    /// Heads the line and fits, but the system is under memory `level` pressure and the pool is not empty (#685).
    case waitingForMemory(level: MemoryPressure, used: Int, budget: Int, holders: [Ticket])
    /// `folder` (`Ticket.buildFolder`) is in use by `holder` (running), or will be by `holder` (unadmitted: a waiter
    /// ahead in line that gets in first) (#815). Takes no budget.
    case waitingForFolder(folder: String, holder: Ticket)
    /// `folder`'s build database is locked by `pid`, a build outside the queue (`BuildLock`, #1009). Takes no budget.
    case waitingForOutsideBuild(folder: String, pid: Int32)
}

/// Weighted admission by response ratio (#752), with backfill and aging (#688). Pure: the store calls it under the pool `.lock`.
public enum Admission {
    /// A ticket that does not fit and has waited this long (since `enqueuedAt`) stops backfill past it (no starvation).
    public static let agingThreshold: TimeInterval = 300

    /// Tickets inside an unexpired priority worktree first, by `lineSeq` (= `seq` unless a retry inherited a place, #1008).
    /// Then tickets of a worktree in `lent` (exact path; a running lock ticket lends it priority, #1561), by `lineSeq`; never
    /// an older writer's (`Ticket.lentOrder`).
    /// Then ranked tickets (`Ticket.ratioOrder` writer, a `predicted` run) by response ratio (wait + run) / run, highest
    /// first: short runs go first, and every waiter's ratio grows until it does (no starvation). Then the rest (older writers, a pool without history: FIFO) by `lineSeq`; an
    /// older writer orders by `seq` itself, so ranking its tickets last means a ranked ticket never waits on one that may
    /// be waiting on it. Ratio ties by `lineSeq`. `lineSeq` ≤ `seq`, so whenever an older writer (by `seq`) puts a
    /// ticket ahead of another, `lineSeq` agrees: no mutual wait.
    public static func order(
        _ waiting: [Ticket], priority: Priority?, now: Date, predicted: RunPrediction = .none, lent: Set<String> = []
    ) -> [Ticket] {
        let active = priority.flatMap { $0.isActive(now: now) ? $0 : nil }
        // Rank computed once per ticket, not per comparison.
        let ranked = waiting.map { ticket -> (ticket: Ticket, tier: Int, ratio: Double) in
            if active?.matches(ticket) == true { return (ticket, 0, 0) }
            if isLifted(ticket, lent: lent) { return (ticket, 1, 0) }
            guard ticket.ratioOrder == true, let seconds = predicted.seconds(for: ticket) else { return (ticket, 3, 0) }
            let run = max(1, seconds)  // a 0 s history (no-op runs) must not divide by zero
            return (ticket, 2, (max(0, now.timeIntervalSince(ticket.enqueuedAt)) + run) / run)
        }
        return ranked.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.ratio != b.ratio { return a.ratio > b.ratio }
            // `lineSeq`: a retry keeps an abandoned attempt's place (#1008); `seq` breaks its ties.
            if a.ticket.lineSeq != b.ticket.lineSeq { return a.ticket.lineSeq < b.ticket.lineSeq }
            return a.ticket.seq < b.ticket.seq
        }.map(\.ticket)
    }

    /// Whether `order` could depend on predictions: two or more ranked-writer waiters outside the active and lent priority. The
    /// store reads the history only then (`HeldTicket.tryAdmit`, `SlotStore.snapshot`).
    static func needsPrediction(_ waiting: [Ticket], priority: Priority?, now: Date, lent: Set<String> = []) -> Bool {
        let active = priority.flatMap { $0.isActive(now: now) ? $0 : nil }
        return waiting.lazy.filter { $0.ratioOrder == true && active?.matches($0) != true && !isLifted($0, lent: lent) }.prefix(2).count == 2
    }

    static func isLifted(_ ticket: Ticket, lent: Set<String>) -> Bool { ticket.lentOrder == true && lent.contains(ticket.worktree) }

    /// Running tickets, oldest admission first (`seq` breaks ties).
    public static func holders(_ live: [Ticket]) -> [Ticket] {
        live.filter { $0.admittedAt != nil }.sorted { a, b in
            let aAt = a.admittedAt ?? .distantPast, bAt = b.admittedAt ?? .distantPast
            return aAt != bAt ? aAt < bAt : a.seq < b.seq
        }
    }

    /// Walks the ordered waiting line with `free = budget − used`: a ticket that fits (`weight ≤ free`, or nothing runs
    /// nor is reserved ahead of it) reserves its weight; `own` is admitted iff it fits when reached. A ticket that does
    /// not fit is backfilled past, unless it has waited `agingThreshold`: then everyone behind it waits. Each
    /// decision still checks fit against what is admitted, so older strict head-of-line binaries only under-admit.
    /// `budget` below 1 counts as 1. `predicted` orders the line (`order`). Build folder (#815): a running ticket on
    /// `own.buildFolder`, or a waiter ahead on it that gets in first, holds `own` (`.waitingForFolder`, before any fit or
    /// memory check). `outside` = folders a build outside the queue holds (folder: pid, #1009): the same hold
    /// (`.waitingForOutsideBuild`) unless a running ticket owns the folder (its own build locks it). Memory gate: under `memory` warn/critical (`MemoryGate.level`) a ticket that fits waits unless
    /// nothing runs.
    public static func decide(
        own: Ticket, live: [Ticket], budget: Int, priority: Priority?, now: Date, memory: MemoryPressure = .normal,
        predicted: RunPrediction = .none, outside: [String: Int32] = [:], lent: Set<String> = []
    ) -> AdmissionResult {
        if own.admittedAt != nil { return .admitted }
        let budget = max(1, budget)
        let others = live.filter { !isSame($0, own) }
        let running = holders(others)
        if let folder = own.buildFolder, let holder = running.first(where: { $0.buildFolder == folder }) {
            return .waitingForFolder(folder: folder, holder: holder)
        }
        if let folder = own.buildFolder, let pid = outside[folder] { return .waitingForOutsideBuild(folder: folder, pid: pid) }
        let used = usedWeight(running)
        let line = order(others.filter { $0.admittedAt == nil } + [own], priority: priority, now: now, predicted: predicted, lent: lent)
        let index = line.firstIndex { isSame($0, own) } ?? 0
        let held = folders(running).union(outside.keys)
        switch walk(index, line: line, free: budget - used, idle: used == 0, now: now, held: held) {
        case .noRoom: return .waiting(position: index + 1, used: used, budget: budget, holders: running)
        case .folder(let folder, let ahead): return .waitingForFolder(folder: folder, holder: ahead)
        case .fits: break
        }
        // Per pool, not across `gatedPools`: a vm holder's nested `boot ui vm` xcode ticket would wait for itself.
        guard used > 0, memory != .normal else { return .admitted }
        return .waitingForMemory(level: memory, used: used, budget: budget, holders: running)
    }

    enum Walk: Equatable {
        case fits, noRoom
        /// A waiter ahead that gets in first takes the target's build folder.
        case folder(String, Ticket)
    }

    /// Whether `line[target]` gets capacity after every ticket ahead of it that fits reserves its weight and its build
    /// folder. `held` = the folders held by running tickets or outside builds: a waiter ahead on one of them (or on one reserved ahead of it)
    /// reserves nothing and never stops backfill (freed budget would not admit it).
    static func walk(_ target: Int, line: [Ticket], free: Int, idle: Bool, now: Date, held: Set<String>) -> Walk {
        var free = free, reserved = false
        var taken: [String: Ticket] = [:]
        for ticket in line[..<target] {
            if let folder = ticket.buildFolder, held.contains(folder) || taken[folder] != nil { continue }
            if ticket.weight <= free || (idle && !reserved) {
                free -= ticket.weight
                reserved = true
                if let folder = ticket.buildFolder { taken[folder] = ticket }
            } else if now.timeIntervalSince(ticket.enqueuedAt) >= agingThreshold {
                return .noRoom
            }
        }
        if let folder = line[target].buildFolder, let ahead = taken[folder] { return .folder(folder, ahead) }
        return line[target].weight <= free || (idle && !reserved) ? .fits : .noRoom
    }

    /// `walk` reaches `.fits` (the memory gate's question, `StoreSnapshot.Pool.memoryHold`).
    static func fits(_ target: Int, line: [Ticket], free: Int, idle: Bool, now: Date, held: Set<String>) -> Bool {
        walk(target, line: line, free: free, idle: idle, now: now, held: held) == .fits
    }

    /// The build folders `running` holds.
    static func folders(_ running: [Ticket]) -> Set<String> { Set(running.compactMap(\.buildFolder)) }

    /// The weight other admitted tickets in `live` hold (`own` excluded): what `own` runs beside (`XCSLOT_JOBS`).
    static func used(besides own: Ticket, live: [Ticket]) -> Int {
        usedWeight(holders(live.filter { !isSame($0, own) }))
    }

    static func usedWeight(_ running: [Ticket]) -> Int { running.reduce(0) { $0 + $1.weight } }

    static func isSame(_ a: Ticket, _ b: Ticket) -> Bool { a.seq == b.seq && a.pid == b.pid && a.pool == b.pool }
}
