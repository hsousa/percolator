import Foundation
@testable import PercolatorProtocol

/// Version 113's message field pins (#806): 112's plus the live low-space state.
extension WireSurfaceTests {
    static let messageFieldSurfaces113: [String: [String]] = messageFieldSurfaces112.merging([
        "DiskLowVolume": ["freeBytes", "thresholdBytes", "volumePath"],
        "DiskLowSpaceState": ["volumes"],
    ]) { _, added in added }

    /// The keys of 113's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields113() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let volume = DiskLowVolume(volumePath: "/", freeBytes: 1, thresholdBytes: 2)
        return try [
            "DiskLowVolume": keys(volume),
            "DiskLowSpaceState": keys(DiskLowSpaceState(volumes: [volume])),
        ]
    }
}
