import Foundation
internal import GRDB

/// The tables of unsent notes (ADR 0069), one per kind of tab.
public enum NoteTable: String, Sendable, CaseIterable {
    /// On the pages of browser tabs (#1644).
    case browser = "browserNote"
    /// On the apps in simulator tabs (#1648).
    case simulator = "simulatorNote"
}

/// One JSON payload per tab. Cascades with the session; a row of a session that isn't stored can't be written.
extension DaemonTransaction {
    public func upsertNotes(in table: NoteTable, tabID: String, sessionID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO \(table.rawValue) (tabID, sessionID, json) VALUES (?, ?, ?)
            ON CONFLICT(tabID) DO UPDATE SET sessionID = excluded.sessionID, json = excluded.json
            """, arguments: [tabID, sessionID, json])
    }

    public func notes(in table: NoteTable) throws -> [(tabID: String, sessionID: String, json: Data)] {
        try Row.fetchAll(db, sql: "SELECT tabID, sessionID, CAST(json AS BLOB) AS json FROM \(table.rawValue) ORDER BY tabID")
            .map { (tabID: $0["tabID"], sessionID: $0["sessionID"], json: $0["json"]) }
    }

    public func deleteNotes(in table: NoteTable, tabID: String) throws {
        try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE tabID = ?", arguments: [tabID])
    }
}
