import Foundation
@testable import PercolatorProtocol

/// Version 81's message field pins (#67): 80's plus `LayoutRevealParams` (`layout.reveal` and `layout.revealed`).
extension WireSurfaceTests {
    static let messageFieldSurfaces81: [String: [String]] = messageFieldSurfaces80.merging([
        "LayoutRevealParams": ["sessionID", "surface"],
    ]) { _, added in added }

    /// The keys of 81's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields81() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "LayoutRevealParams": keys(LayoutRevealParams(sessionID: Self.session.id, surface: .diff)),
        ]
    }
}
