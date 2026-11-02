import Foundation

/// `pools/<pool>/priority`: tickets whose worktree is inside `worktree` (and inside none of `exclude`) go first while
/// `until` is in the future. `exclude` (optional key) = nested worktrees that are someone else's (the daemon's root
/// session priority leaves its project's nested worktree sessions out); a reader that ignores it only over-prioritizes.
public struct Priority: Codable, Sendable, Equatable {
    public var worktree: String
    public var until: Date
    public var exclude: [String]?

    public init(worktree: String, until: Date, exclude: [String]? = nil) {
        self.worktree = worktree
        self.until = until
        self.exclude = exclude.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func isActive(now: Date) -> Bool { until > now }

    public func matches(_ ticket: Ticket) -> Bool {
        ticket.isInside(worktree) && !(exclude ?? []).contains { ticket.isInside($0) }
    }
}

/// Lock order between pools: `vm` < `xcode` < every other pool (alphabetical). Also the order of pools in a snapshot.
public enum PoolRank {
    public static func rank(_ pool: String) -> (Int, String) {
        switch pool {
        case PoolConfig.vmPool: (0, pool)
        case PoolConfig.xcodePool: (1, pool)
        default: (2, pool)
        }
    }
}
