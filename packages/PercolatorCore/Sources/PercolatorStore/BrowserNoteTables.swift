import Foundation
internal import GRDB

/// The unsent page notes of browser tabs (#1644, ADR 0069): one JSON payload per tab. Cascades with the session; a row of a
/// session that isn't stored can't be written.
extension DaemonTransaction {
    public func upsertBrowserNotes(tabID: String, sessionID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO browserNote (tabID, sessionID, json) VALUES (?, ?, ?)
            ON CONFLICT(tabID) DO UPDATE SET sessionID = excluded.sessionID, json = excluded.json
            """, arguments: [tabID, sessionID, json])
    }

    public func browserNotes() throws -> [(tabID: String, sessionID: String, json: Data)] {
        try Row.fetchAll(db, sql: "SELECT tabID, sessionID, CAST(json AS BLOB) AS json FROM browserNote ORDER BY tabID")
            .map { (tabID: $0["tabID"], sessionID: $0["sessionID"], json: $0["json"]) }
    }

    public func deleteBrowserNotes(tabID: String) throws {
        try db.execute(sql: "DELETE FROM browserNote WHERE tabID = ?", arguments: [tabID])
    }
}
