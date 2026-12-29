import Foundation
@testable import PercolatorProtocol

/// Version 258's message field pins (#1679): 257's plus the agent driving a browser tab.
extension WireSurfaceTests {
    static let messageFieldSurfaces258: [String: [String]] = messageFieldSurfaces257.merging([
        "BrowserDriver": ["agentID"],
        "BrowserTab": ((messageFieldSurfaces257["BrowserTab"] ?? []) + ["driver"]).sorted(),
    ]) { $1 }

    /// The keys of 258's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields258() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let driver = BrowserDriver(agentID: AgentID(host: HostID(rawValue: "h"), local: "a"))
        return try [
            "BrowserDriver": keys(driver),
            "BrowserTab": Set(messageFields254()["BrowserTab"] ?? []).union(keys(BrowserTab(id: browserTab, url: "u", driver: driver))).sorted(),
        ]
    }
}
