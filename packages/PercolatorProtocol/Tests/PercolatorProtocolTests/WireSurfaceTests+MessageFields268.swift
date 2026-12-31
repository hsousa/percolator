import Foundation
@testable import PercolatorProtocol

/// Version 268's message field pins (#1707): 267's plus Percolator's section in an issue page.
extension WireSurfaceTests {
    static let messageFieldSurfaces268: [String: [String]] = messageFieldSurfaces267.merging([
        "BrowserSectionAction": ["item", "sessionID", "tabID"],
        "HostSettings": ((messageFieldSurfaces267["HostSettings"] ?? []) + ["browserIssueSection"]).sorted(),
    ]) { $1 }

    /// The keys of 268's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields268() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserIssueSection: true)
        return try [
            "BrowserSectionAction": WorkItemRecognizer.item(for: "https://github.com/a/b/issues/1").map {
                try keys(BrowserSectionAction(sessionID: SessionID(host: browserTab.host, local: "s"), tabID: browserTab, item: $0))
            } ?? [],
            "HostSettings": Set(messageFields256()["HostSettings"] ?? []).union(keys(settings)).sorted(),
        ]
    }
}
