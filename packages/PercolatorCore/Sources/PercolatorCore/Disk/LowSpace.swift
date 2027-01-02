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

/// `statfs`: mount point, size and the blocks free now. Never the capacity "available for important usage": it counts
/// space macOS might purge (over 140 GB on a volume with 67 GB free), so a full disk never looked low.
struct SystemVolumeSpace: VolumeSpaceReading {
    func space(of url: URL) -> VolumeSpace? {
        var stats = statfs()
        guard statfs(url.path, &stats) == 0 else { return nil }
        let mountPath = withUnsafeBytes(of: stats.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let blockSize = Int64(stats.f_bsize)
        let total = Int64(stats.f_blocks) * blockSize
        let free = min(Int64(clamping: stats.f_bavail) * blockSize, total)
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
        return configured(configuredGB)
    }

    /// GB as bytes; nil = off (`0`). Past Int64 (`1e10` GB) the conversion would trap: `.max`.
    fileprivate static func configured(_ gigabytes: Double) -> Int64? {
        guard gigabytes > 0 else { return nil }
        let bytes = (gigabytes * bytesPerGB).rounded()
        return bytes < Double(Int64.max) ? Int64(bytes) : .max
    }
}

/// `disk.buildLimit` (ADR 0080).
enum BuildLimit {
    /// What the build output of Percolator's worktrees may take on a volume: the configured GB, else max(50 GB, an eighth
    /// of `total`). Nil = no limit (`0`).
    static func bytes(configuredGB: Double?, total: Int64) -> Int64? {
        guard let configuredGB else { return max(LowSpaceThreshold.floorBytes, total / 8) }
        return LowSpaceThreshold.configured(configuredGB)
    }
}
