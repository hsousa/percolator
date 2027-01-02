import Foundation
import os

/// `disk.reclaim`'s deletions (#804), off the actor: call on `BlockingIO`. Each path is measured just before it goes.
enum ReclaimDeletion {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "disk")

    /// Deletes each declared match through the daemon sweep's own checks (no link on the way, no checkout or live
    /// `.running` inside, nothing the project needs), measuring it first. `removed` = the relatives deleted, in order.
    static func matches(_ plan: DisposableSweeper.Plan) -> (bytes: Int64, removedAny: Bool, removed: [String]) {
        var bytes: Int64 = 0
        var removed: [String] = []
        for relative in plan.targets {
            let size = DiskSizer.allocatedBytes(of: plan.root.path + "/" + relative)
            if DisposableSweeper.delete(relative, of: plan) {
                bytes += size
                removed.append(relative)
            }
        }
        return (bytes, !removed.isEmpty, removed)
    }

    /// Deletes folders Percolator found outside any checkout (DerivedData, simulator caches), measuring each first.
    static func folders(_ paths: [String]) -> (bytes: Int64, removedAny: Bool) {
        var bytes: Int64 = 0
        var removedAny = false
        for path in paths {
            let size = DiskSizer.allocatedBytes(of: path)
            do {
                try FileManager.default.removeItem(atPath: path)
                bytes += size
                removedAny = true
            } catch {
                logger.error("Couldn't delete \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return (bytes, removedAny)
    }
}
