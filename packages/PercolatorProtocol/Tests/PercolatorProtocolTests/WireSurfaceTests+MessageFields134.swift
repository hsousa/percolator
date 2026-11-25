import Foundation
@testable import PercolatorProtocol

/// Version 134's message field pins (#931): 133's plus `BrowserNavigateParams.path`.
extension WireSurfaceTests {
    static let messageFieldSurfaces134: [String: [String]] = messageFieldSurfaces133.merging([
        "BrowserNavigateParams": ["path", "tabID", "url"],
    ]) { _, added in added }

    /// The keys of 134's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields134() throws -> [String: [String]] {
        let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "t")
        let navigate = BrowserNavigateParams(tabID: tab, url: "", path: "/tmp/x/index.html")
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(navigate)) as? [String: Any]
        return ["BrowserNavigateParams": object?.keys.sorted() ?? []]
    }
}
