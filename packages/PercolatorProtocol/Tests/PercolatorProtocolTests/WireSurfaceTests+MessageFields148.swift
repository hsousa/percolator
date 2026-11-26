import Foundation
@testable import PercolatorProtocol

/// Version 148's message field pins (#870): 146's plus the `history.search` types.
extension WireSurfaceTests {
    static let messageFieldSurfaces148: [String: [String]] = messageFieldSurfaces146.merging([
        "HistorySearchHit": [
            "agentID", "conversationID", "current", "matches", "position", "role", "sessionID", "snippet", "time",
        ],
        "HistorySearchMatch": ["length", "start"],
        "HistorySearchParams": ["agentID", "cursor", "limit", "projectID", "query", "sessionID"],
        "HistorySearchResults": ["hits", "nextCursor"],
    ]) { _, added in added }

    /// The keys of 148's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields148() throws -> [String: [String]] {
        let agent = AgentID(host: HostID(rawValue: "local"), local: "a")
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        let match = HistorySearchMatch(start: 0, length: 3)
        let hit = HistorySearchHit(
            agentID: agent, sessionID: session, conversationID: "c", current: true, position: 0, role: .user,
            time: Date(timeIntervalSince1970: 0), snippet: "abc", matches: [match]
        )
        let params = HistorySearchParams(
            query: "abc", projectID: ProjectID(host: HostID(rawValue: "local"), local: "p"), sessionID: session, agentID: agent, limit: 1, cursor: "c"
        )
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "HistorySearchHit": try keys(hit), "HistorySearchMatch": try keys(match), "HistorySearchParams": try keys(params),
            "HistorySearchResults": try keys(HistorySearchResults(hits: [hit], nextCursor: "n")),
        ]
    }
}
