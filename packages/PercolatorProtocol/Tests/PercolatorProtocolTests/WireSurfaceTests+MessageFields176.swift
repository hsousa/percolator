import Foundation
@testable import PercolatorProtocol

/// Version 176's message field pins (#1228): 175's plus `BrowserMenuItem.copy`.
extension WireSurfaceTests {
    static let messageFieldSurfaces176: [String: [String]] = messageFieldSurfaces175.merging([
        "BrowserMenuItem": ["checked", "copy", "enabled", "separator", "title"],
    ]) { _, added in added }

    /// The keys of 176's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields176() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserMenuItem": keys(BrowserMenuItem(title: "Copy Link", copy: "https://a.test/")),
        ]
    }
}
