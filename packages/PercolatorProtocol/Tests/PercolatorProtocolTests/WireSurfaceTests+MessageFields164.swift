import Foundation
@testable import PercolatorProtocol

/// Version 164's message field pins (#1150, ADR 0037): 163's plus the `history.read` types and `HistorySearchHit`'s names.
extension WireSurfaceTests {
    static let messageFieldSurfaces164: [String: [String]] = messageFieldSurfaces163.merging([
        "HistorySearchHit": [
            "agentID", "archived", "conversationID", "current", "matches", "position", "projectName", "role", "sessionID", "sessionName", "snippet", "time",
        ],
        "HistoryReadParams": ["after", "agentID", "around", "before", "conversationID", "limit", "sessionID"],
        "HistoryReadPage": [
            "agentID", "archived", "conversationID", "current", "earlier", "entries", "later", "projectName", "sessionID", "sessionName", "total",
        ],
        "HistoryReadEntry": ["omittedBytes", "position", "role", "text", "time", "tools"],
        "HistoryReadTool": ["input", "isError", "name", "omittedBytes", "result"],
    ]) { _, added in added }

    /// The keys of 164's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields164() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "local"), local: "a")
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        let hit = HistorySearchHit(
            agentID: agent, sessionID: session, conversationID: "c", current: true, position: 0, role: .user,
            time: Date(timeIntervalSince1970: 0), snippet: "abc", matches: [HistorySearchMatch(start: 0, length: 3)],
            sessionName: "n", projectName: "p", archived: false
        )
        let tool = HistoryReadTool(name: "Bash", input: "ls", result: "ok", isError: false, omittedBytes: 1)
        let entry = HistoryReadEntry(
            position: 0, role: .assistant, time: Date(timeIntervalSince1970: 0), text: "t", tools: [tool], omittedBytes: 2
        )
        let params = HistoryReadParams(sessionID: session, agentID: agent, conversationID: "c", around: 1, before: 2, after: 3, limit: 4)
        let page = HistoryReadPage(
            agentID: agent, sessionID: session, conversationID: "c", current: true, total: 1, entries: [entry], earlier: 0, later: 2,
            sessionName: "n", projectName: "p", archived: true
        )
        return try [
            "HistorySearchHit": keys(hit), "HistoryReadParams": keys(params), "HistoryReadPage": keys(page),
            "HistoryReadEntry": keys(entry), "HistoryReadTool": keys(tool),
        ]
    }
}
