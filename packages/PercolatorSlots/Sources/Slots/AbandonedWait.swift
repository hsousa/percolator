import Foundation

/// The place of a waiter that ended without admission (#1008): `pools/<pool>/abandoned/<fileName>`. A tool timeout
/// that kills a queued run and retries it must not put the retry behind work that arrived after the first attempt.
/// The next enqueue of the same argv (`Ticket.commandHash`) in the same worktree within `window` inherits `enqueuedAt` (HRRN wait, aging)
/// and `lineSeq` (`Ticket.orderSeq`: priority and FIFO tiers), then deletes the file (one use).
struct AbandonedWait: Codable, Sendable, Equatable {
    /// How long after the abandonment a retry still inherits the place.
    static let window: TimeInterval = 600
    static let directoryName = "abandoned"
    /// Larger files are unreadable (deleted): one place is ~400 bytes.
    static let maxBytes = 4 * 1024

    var worktree: String
    /// `Ticket.commandHash` of the abandoned run (whole argv; `command` is cut at 200 characters).
    var commandHash: String
    var enqueuedAt: Date
    var lineSeq: UInt64
    /// When the store noticed the waiter gone (a killed process writes nothing; the next sweep records it).
    var abandonedAt: Date

    /// `<16 hex of FNV-1a 64 over worktree NUL commandHash>.json`; the file's fields are checked on use (collisions).
    static func fileName(worktree: String, commandHash: String) -> String {
        Ticket.fnv1a([Array(worktree.utf8), Array(commandHash.utf8)]) + ".json"
    }

    /// nil for a ticket without `commandHash` (an older writer's): no retry could match it.
    static func fileName(for ticket: Ticket) -> String? {
        ticket.commandHash.map { fileName(worktree: ticket.worktree, commandHash: $0) }
    }

    /// The place `ticket` leaves at `now`, keeping an older place already recorded for the same command (`existing`).
    static func left(by ticket: Ticket, commandHash: String, now: Date, existing: AbandonedWait?) -> AbandonedWait {
        var place = AbandonedWait(
            worktree: ticket.worktree, commandHash: commandHash, enqueuedAt: ticket.enqueuedAt, lineSeq: ticket.lineSeq, abandonedAt: now
        )
        if let existing, existing.matches(worktree: ticket.worktree, commandHash: commandHash), !existing.isExpired(now: now) {
            place.enqueuedAt = min(place.enqueuedAt, existing.enqueuedAt)
            place.lineSeq = min(place.lineSeq, existing.lineSeq)
        }
        return place
    }

    func matches(worktree: String, commandHash: String) -> Bool { self.worktree == worktree && self.commandHash == commandHash }

    /// Past `window`, or stamped further ahead than `window` (a clock change or a forged file never keeps a place).
    func isExpired(now: Date) -> Bool {
        let age = now.timeIntervalSince(abandonedAt)
        return age > Self.window || age < -Self.window
    }
}
