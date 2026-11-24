import Foundation
@testable import PercolatorProtocol

/// Version 129's message field pins (#929): 128's plus `BrowserOpenParams.path`.
extension WireSurfaceTests {
    static let messageFieldSurfaces129: [String: [String]] = messageFieldSurfaces128.merging([
        "BrowserOpenParams": ["path", "region", "sessionID", "url"],
    ]) { _, added in added }

    /// The keys of 129's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields129() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserOpenParams": keys(BrowserOpenParams(sessionID: session.id, url: "", region: .side, path: "site/index.html")),
        ]
    }
}
