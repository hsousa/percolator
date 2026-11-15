import Foundation

public enum AdmissionResult: Sendable, Equatable {
    case admitted
    /// `position` is 1-based (1 = head of the line); `holders` are the running tickets, oldest admission first.
    case waiting(position: Int, used: Int, budget: Int, holders: [Ticket])
    /// Heads the line and fits, but the system is under memory `level` pressure and the pool is not empty (#685).
    case waitingForMemory(level: MemoryPressure, used: Int, budget: Int, holders: [Ticket])
}

/// Weighted FIFO admission with backfill and aging (#688). Pure: the store calls it under the pool `.lock`.
public enum Admission {
    /// A ticket that does not fit and has waited this long (since `enqueuedAt`) stops backfill past it (no starvation).
    public static let agingThreshold: TimeInterval = 300

    /// Tickets inside an unexpired priority worktree first, then by `seq`.
    public static func order(_ waiting: [Ticket], priority: Priority?, now: Date) -> [Ticket] {
        let active = priority.flatMap { $0.isActive(now: now) ? $0 : nil }
        return waiting.sorted { a, b in
            let aFirst = active?.matches(a) ?? false, bFirst = active?.matches(b) ?? false
            if aFirst != bFirst { return aFirst }
            return a.seq < b.seq
        }
    }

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
    /// `budget` below 1 counts as 1. Memory gate: under `memory` warn/critical (`MemoryGate.level`) a ticket that
    /// fits waits unless nothing runs.
    public static func decide(
        own: Ticket, live: [Ticket], budget: Int, priority: Priority?, now: Date, memory: MemoryPressure = .normal
    ) -> AdmissionResult {
        if own.admittedAt != nil { return .admitted }
        let budget = max(1, budget)
        let others = live.filter { !isSame($0, own) }
        let running = holders(others)
        let used = usedWeight(running)
        let line = order(others.filter { $0.admittedAt == nil } + [own], priority: priority, now: now)
        let index = line.firstIndex { isSame($0, own) } ?? 0
        guard fits(index, line: line, free: budget - used, idle: used == 0, now: now) else {
            return .waiting(position: index + 1, used: used, budget: budget, holders: running)
        }
        // Per pool, not across `gatedPools`: a vm holder's nested `boot ui vm` xcode ticket would wait for itself.
        guard used > 0, memory != .normal else { return .admitted }
        return .waitingForMemory(level: memory, used: used, budget: budget, holders: running)
    }

    /// Whether `line[target]` gets capacity after every ticket ahead of it that fits reserves its weight.
    static func fits(_ target: Int, line: [Ticket], free: Int, idle: Bool, now: Date) -> Bool {
        var free = free, reserved = false
        for ticket in line[..<target] {
            if ticket.weight <= free || (idle && !reserved) {
                free -= ticket.weight
                reserved = true
            } else if now.timeIntervalSince(ticket.enqueuedAt) >= agingThreshold {
                return false
            }
        }
        return line[target].weight <= free || (idle && !reserved)
    }

    /// The weight other admitted tickets in `live` hold (`own` excluded): what `own` runs beside (`XCSLOT_JOBS`).
    static func used(besides own: Ticket, live: [Ticket]) -> Int {
        usedWeight(holders(live.filter { !isSame($0, own) }))
    }

    static func usedWeight(_ running: [Ticket]) -> Int { running.reduce(0) { $0 + $1.weight } }

    static func isSame(_ a: Ticket, _ b: Ticket) -> Bool { a.seq == b.seq && a.pid == b.pid && a.pool == b.pool }
}
