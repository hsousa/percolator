import Foundation
internal import GRDB

/// Back/Forward of browser tabs (#1666, ADR 0070): one JSON payload per tab. Cascades with the session; a row of a
/// session that isn't stored can't be written.
extension DaemonTransaction {
    public func upsertBrowserHistory(tabID: String, sessionID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO browserHistory (tabID, sessionID, json) VALUES (?, ?, ?)
            ON CONFLICT(tabID) DO UPDATE SET sessionID = excluded.sessionID, json = excluded.json
            """, arguments: [tabID, sessionID, json])
    }

    public func browserHistories() throws -> [(tabID: String, sessionID: String, json: Data)] {
        try Row.fetchAll(db, sql: "SELECT tabID, sessionID, CAST(json AS BLOB) AS json FROM browserHistory ORDER BY tabID")
            .map { (tabID: $0["tabID"], sessionID: $0["sessionID"], json: $0["json"]) }
    }

    public func deleteBrowserHistory(tabID: String) throws {
        try db.execute(sql: "DELETE FROM browserHistory WHERE tabID = ?", arguments: [tabID])
    }
}
