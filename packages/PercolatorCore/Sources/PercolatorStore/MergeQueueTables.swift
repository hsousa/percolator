import Foundation
internal import GRDB

/// The merge queue's tables (#1590): a project's queue record and its entries, each one JSON payload. Both cascade with
/// the project; a row of a project that isn't stored can't be written.
extension DaemonTransaction {
    public func upsertMergeQueue(projectID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO mergeQueue (projectID, json) VALUES (?, ?)
            ON CONFLICT(projectID) DO UPDATE SET json = excluded.json
            """, arguments: [projectID, json])
    }

    public func mergeQueue(projectID: String) throws -> Data? {
        try Data.fetchOne(db, sql: "SELECT CAST(json AS BLOB) FROM mergeQueue WHERE projectID = ?", arguments: [projectID])
    }

    public func upsertMergeQueueEntry(id: String, projectID: String, json: Data) throws {
        try db.execute(sql: """
            INSERT INTO mergeQueueEntry (id, projectID, json) VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET json = excluded.json
            """, arguments: [id, projectID, json])
    }

    /// The project's entries by id, in no meaningful order (the payload holds the place in the queue).
    public func mergeQueueEntries(projectID: String) throws -> [(id: String, json: Data)] {
        try Row.fetchAll(
            db, sql: "SELECT id, CAST(json AS BLOB) AS json FROM mergeQueueEntry WHERE projectID = ? ORDER BY id", arguments: [projectID]
        ).map { (id: $0["id"], json: $0["json"]) }
    }

    public func deleteMergeQueueEntry(id: String) throws {
        try db.execute(sql: "DELETE FROM mergeQueueEntry WHERE id = ?", arguments: [id])
    }
}
