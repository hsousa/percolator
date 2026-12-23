import Foundation
@testable import PercolatorProtocol

/// Version 225's message field pins (#1454): 224's plus `SessionSeenParams`.
extension WireSurfaceTests {
    static let messageFieldSurfaces225: [String: [String]] = messageFieldSurfaces224.merging([
        "SessionSeenParams": ["agentID", "sessionID"],
    ]) { $1 }

    /// The keys of 225's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields225() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let seen = SessionSeenParams(sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a"))
        let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(seen)) as? [String: Any]
        return ["SessionSeenParams": object?.keys.sorted() ?? []]
    }
}
