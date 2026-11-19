import Foundation

/// `disk.lowSpace` event (106, #803, ADR 0017): a volume holding Percolator's worktrees went below `disk.lowSpace`, and the
/// daemon either trashed free pool slots (`trashedSlots` > 0) or found nothing left to free (`stillLow`). Sent once per
/// episode (until the volume is above the threshold again). Carries no state; clients notify from it (no
/// `NotificationKind`: `HostNotification` needs a session).
public struct DiskLowSpace: Codable, Hashable, Sendable {
    /// The volume's mount point.
    public var volumePath: String
    /// Free bytes after the reclaim.
    public var freeBytes: Int64
    public var thresholdBytes: Int64
    /// Free bytes gained while trashing slots (0 when none were trashed).
    public var freedBytes: Int64
    public var trashedSlots: Int
    /// Still below the threshold with nothing left the daemon may free on its own.
    public var stillLow: Bool

    public init(volumePath: String, freeBytes: Int64, thresholdBytes: Int64, freedBytes: Int64, trashedSlots: Int, stillLow: Bool) {
        self.volumePath = volumePath
        self.freeBytes = freeBytes
        self.thresholdBytes = thresholdBytes
        self.freedBytes = freedBytes
        self.trashedSlots = trashedSlots
        self.stillLow = stillLow
    }
}
