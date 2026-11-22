import Foundation
@testable import PercolatorProtocol

/// Version 119's message field pins (#905): 114's plus the `agent.compact` types.
extension WireSurfaceTests {
    static let messageFieldSurfaces119: [String: [String]] = messageFieldSurfaces114.merging([
        "AgentCompactParams": ["agentID", "focus", "minTokens"],
        "AgentCompactResult": ["contextTokens", "queued", "skipped"],
    ]) { _, added in added }

    /// The keys of 119's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields119() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        return try [
            "AgentCompactParams": keys(AgentCompactParams(agentID: agent, focus: "f", minTokens: 1)),
            "AgentCompactResult": keys(AgentCompactResult(queued: false, contextTokens: 1, skipped: .small)),
        ]
    }
}
