import Foundation
@testable import PercolatorProtocol

/// Version 77's message field pins (#321): 76's plus the browser site approval types.
extension WireSurfaceTests {
    static let messageFieldSurfaces77: [String: [String]] = messageFieldSurfaces76.merging([
        "BrowserSiteGrant": ["decision", "site"],
        "BrowserApprovalRequest": ["firstGrant", "id", "project", "sessionID", "site", "tabID", "url"],
        "BrowserSitesProject": ["project"],
        "BrowserSitesRevokeParams": ["project", "site"],
        "BrowserSitesAnswerParams": ["answer", "requestID"],
        "BrowserSitesClearParams": ["project", "site"],
    ]) { _, added in added }

    /// The keys of 77's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields77() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserSiteGrant": keys(BrowserSiteGrant(site: "example.com", decision: .deny)),
            "BrowserApprovalRequest": keys(BrowserApprovalRequest(
                id: "r", sessionID: Self.session.id, tabID: Self.browserTab, project: "/p", site: "example.com", url: "https://example.com/", firstGrant: true)),
            "BrowserSitesProject": keys(BrowserSitesProject(project: "/p")),
            "BrowserSitesRevokeParams": keys(BrowserSitesRevokeParams(project: "/p", site: "example.com")),
            "BrowserSitesAnswerParams": keys(BrowserSitesAnswerParams(requestID: "r", answer: .allow)),
            "BrowserSitesClearParams": keys(BrowserSitesClearParams(project: "/p", site: "example.com")),
        ]
    }
}
