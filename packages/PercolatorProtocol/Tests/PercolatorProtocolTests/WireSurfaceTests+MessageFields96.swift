import Foundation
@testable import PercolatorProtocol

/// Version 96's message field pins (#524): 95's plus `PairingInfo` (first pinned here) with `quiet`.
extension WireSurfaceTests {
    static let messageFieldSurfaces96: [String: [String]] = messageFieldSurfaces95.merging([
        "PairingInfo": ["code", "deviceName", "expiresAt", "id", "quiet"],
    ]) { _, added in added }

    /// The keys of 96's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields96() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["PairingInfo": keys(PairingInfo(
            id: "p", code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 0), quiet: true
        ))]
    }
}
