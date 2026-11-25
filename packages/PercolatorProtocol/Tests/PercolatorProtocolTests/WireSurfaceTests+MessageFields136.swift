import Foundation
@testable import PercolatorProtocol

/// Version 136's message field pins (#957): 135's plus the `status` viewer kind.
extension WireSurfaceTests {
    static let messageFieldSurfaces136: [String: [String]] = messageFieldSurfaces135.merging([
        "BrowserViewerEvent.status": ["kind", "sessionID", "status", "tabID"],
    ]) { _, added in added }

    /// The keys of 136's new kind (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields136() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let event = BrowserViewerEvent(sessionID: SessionID(host: host, local: "s"), tabID: BrowserTabID(host: host, local: "b"),
                                       kind: .status("https://a.test/"))
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(event)) as? [String: Any]
        return ["BrowserViewerEvent.status": object?.keys.sorted() ?? []]
    }
}
