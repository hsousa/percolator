import Foundation
@testable import PercolatorProtocol

/// Version 149's message field pins (#1044): 148's plus the golden VM images in `disk.usage`/`disk.reclaim`.
extension WireSurfaceTests {
    static let messageFieldSurfaces149: [String: [String]] = messageFieldSurfaces148.merging([
        "DiskCheckoutUsage": [
            "derivedDataBytes", "disposableBytes", "disposablePaths", "path", "sessionIDs", "simulatorBytes", "slot",
            "vmResultsNotIgnored", "worktreeBytes",
        ],
        "DiskReclaimItem": ["build", "kind", "path", "udid"],
        "DiskUsage": ["checkouts", "databaseBackupBytes", "databaseBytes", "projectID", "scannedAt", "vmImages", "volumes"],
        "DiskVMImage": ["build", "current", "name", "sizeBytes"],
    ]) { _, added in added }

    /// The keys of 149's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields149() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let image = DiskVMImage(build: "27A1", name: "xcslot-golden-27A1", sizeBytes: 1, current: true)
        let checkout = DiskCheckoutUsage(
            path: "/w", sessionIDs: [], slot: .free, worktreeBytes: 0, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0,
            disposablePaths: [], vmResultsNotIgnored: true
        )
        let usage = DiskUsage(
            projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), scannedAt: Date(timeIntervalSince1970: 0), volumes: [], checkouts: [],
            databaseBytes: 1, databaseBackupBytes: 2, vmImages: [image]
        )
        return [
            "DiskCheckoutUsage": try keys(checkout),
            "DiskReclaimItem": try keys(DiskReclaimItem(kind: .vmImage, path: "/p", udid: "u", build: "27A1")),
            "DiskUsage": try keys(usage), "DiskVMImage": try keys(image),
        ]
    }
}
