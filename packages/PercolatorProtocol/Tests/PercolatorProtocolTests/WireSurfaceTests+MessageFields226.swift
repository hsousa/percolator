import Foundation
@testable import PercolatorProtocol

/// Version 226's message field pins (#1454): 225's plus the agents a client shows.
extension WireSurfaceTests {
    static let messageFieldSurfaces226: [String: [String]] = messageFieldSurfaces225.merging([
        "NotificationsSubscribeParams": ["kinds", "viewing", "viewingAgents"],
    ]) { $1 }

    /// The keys of 226's changed type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields226() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let params = NotificationsSubscribeParams(
            kinds: [.waiting], viewing: [SessionID(host: host, local: "s")], viewingAgents: [AgentID(host: host, local: "a")])
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(params)) as? [String: Any]
        return ["NotificationsSubscribeParams": object?.keys.sorted() ?? []]
    }
}
