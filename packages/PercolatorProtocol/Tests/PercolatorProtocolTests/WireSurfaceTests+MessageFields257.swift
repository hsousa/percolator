import Foundation
@testable import PercolatorProtocol

/// Version 257's message field pins: 256's plus find in page and a reload that ignores the cache.
extension WireSurfaceTests {
    static let messageFieldSurfaces257: [String: [String]] = messageFieldSurfaces256.merging([
        "BrowserFindParams": ["back", "tabID", "text"],
        "BrowserFound": ["active", "count"],
        "BrowserTabTarget": ["ignoringCache", "tabID"],
    ]) { $1 }

    /// The keys of 257's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields257() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserFindParams": keys(BrowserFindParams(tabID: browserTab, text: "a", back: true)),
            "BrowserTabTarget": keys(BrowserTabTarget(tabID: browserTab, ignoringCache: true)),
            "BrowserFound": keys(BrowserFound(count: 2, active: 1)),
        ]
    }
}
