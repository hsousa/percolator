import Foundation

/// Whether the daemon can read what only Full Disk Access grants. Added in 44 (#243).
public struct HostAccess: Codable, Hashable, Sendable {
    /// Whether the daemon can read what only Full Disk Access grants (`TCC.db`). Added in 44.
    public var fullDiskAccess: Bool

    public init(fullDiskAccess: Bool) {
        self.fullDiskAccess = fullDiskAccess
    }
}
