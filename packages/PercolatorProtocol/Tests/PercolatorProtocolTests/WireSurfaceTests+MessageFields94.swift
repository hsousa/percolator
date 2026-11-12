import Foundation
@testable import PercolatorProtocol

/// Version 94's message field pins (#547): 93's plus `BrowserApprovalRequest.asker`.
extension WireSurfaceTests {
    static let messageFieldSurfaces94: [String: [String]] = messageFieldSurfaces93.merging([
        "BrowserApprovalRequest": ["asker", "firstGrant", "id", "project", "sessionID", "site", "tabID", "url"],
    ]) { _, added in added }

    /// The keys of 94's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields94() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try ["BrowserApprovalRequest": keys(BrowserApprovalRequest(
            id: "r", sessionID: Self.session.id, tabID: Self.browserTab, project: "/p", site: "example.com",
            url: "https://example.com/", firstGrant: true, asker: "from \"x\" on this Mac, outside Percolator"
        ))]
    }
}
