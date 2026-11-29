import Foundation
@testable import PercolatorProtocol

/// Version 155's message field pins (#1079): 154's plus `TurnResult` (`hitLimit` added).
extension WireSurfaceTests {
    static let messageFieldSurfaces155: [String: [String]] = messageFieldSurfaces154.merging([
        "TurnResult": ["cacheTTL", "costUSD", "durationMs", "endedAt", "hitLimit", "isError", "subtype", "text"],
    ]) { _, added in added }

    /// The keys of 155's pinned types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields155() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "TurnResult": try keys(TurnResult(
                isError: true, subtype: "error", text: "t", durationMs: 1, costUSD: 0.5, endedAt: Date(timeIntervalSince1970: 0),
                cacheTTL: 300, hitLimit: true
            )),
        ]
    }
}
