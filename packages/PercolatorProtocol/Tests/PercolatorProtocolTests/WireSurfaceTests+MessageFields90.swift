import Foundation
@testable import PercolatorProtocol

/// Version 90's message field pins (#418): 89's plus `BrowserMediaDetachParams.surface`.
extension WireSurfaceTests {
    static let messageFieldSurfaces90: [String: [String]] = messageFieldSurfaces89.merging([
        "BrowserMediaDetachParams": ["surface", "tabID"],
    ]) { _, added in added }

    /// The keys of 90's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields90() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserMediaDetachParams": keys(BrowserMediaDetachParams(tabID: Self.browserTab, surface: .inspector)),
        ]
    }
}
