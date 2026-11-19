import Foundation

/// One volume's size and free space (#803).
public struct VolumeSpace: Sendable, Equatable {
    /// The mount point: identifies the volume.
    public var mountPath: String
    public var total: Int64
    public var free: Int64

    public init(mountPath: String, total: Int64, free: Int64) {
        self.mountPath = mountPath
        self.total = total
        self.free = free
    }
}

/// Reads the volume a path lies on; nil when the path can't be read (gone, unmounted). Tests inject a fake.
public protocol VolumeSpaceReading: Sendable {
    func space(of url: URL) -> VolumeSpace?
}

/// `statfs` for the mount point and size; free = the capacity available for important usage (what Finder shows: purgeable
/// space counts), `statfs` available blocks when that can't be read.
struct SystemVolumeSpace: VolumeSpaceReading {
    func space(of url: URL) -> VolumeSpace? {
        // A fresh URL with no cached values: a reused one would answer an earlier free space.
        var url = URL(fileURLWithPath: url.path, isDirectory: true)
        url.removeAllCachedResourceValues()
        var stats = statfs()
        guard statfs(url.path, &stats) == 0 else { return nil }
        let mountPath = withUnsafeBytes(of: stats.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let blockSize = Int64(stats.f_bsize)
        let total = Int64(stats.f_blocks) * blockSize
        let important = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        let free = important.map { min($0, total) } ?? Int64(stats.f_bavail) * blockSize
        return VolumeSpace(mountPath: mountPath, total: total, free: free)
    }
}

/// `disk.lowSpace` (#803, ADR 0017).
enum LowSpaceThreshold {
    static let bytesPerGB: Double = 1_000_000_000
    /// The default's floor: 50 GB.
    static let floorBytes: Int64 = 50_000_000_000

    /// Free bytes below which a volume is low: the configured GB, else max(50 GB, 5% of `total`). Nil = off (`0`).
    static func bytes(configuredGB: Double?, total: Int64) -> Int64? {
        guard let configuredGB else { return max(floorBytes, total / 20) }
        guard configuredGB > 0 else { return nil }
        // Past Int64 (`1e10` GB) the conversion would trap: such a threshold means "always low".
        let bytes = (configuredGB * bytesPerGB).rounded()
        return bytes < Double(Int64.max) ? Int64(bytes) : .max
    }
}
