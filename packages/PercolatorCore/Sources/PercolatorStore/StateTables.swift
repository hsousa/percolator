import Foundation
internal import GRDB

/// A `project` row: the project's JSON (the only truth); `id` is its wire `"host:local"` id.
public struct StoredProject: Sendable, Hashable {
    public var id: String
    public var json: Data

    public init(id: String, json: Data) {
        self.id = id
        self.json = json
    }
}

/// A `session` row: the session's JSON (layout and tabs included); `projectID` must name a stored project.
public struct StoredSession: Sendable, Hashable {
    public var id: String
    public var projectID: String
    public var json: Data

    public init(id: String, projectID: String, json: Data) {
        self.id = id
        self.projectID = projectID
        self.json = json
    }
}

/// `StateStore`'s tables (#1001).
extension DaemonTransaction {
    /// Inserts or rewrites the project in place. Never `INSERT OR REPLACE`: a replace deletes the row first, which
    /// cascades to its sessions.
    public func upsertProject(_ project: StoredProject) throws {
        try db.execute(
            sql: "INSERT INTO project (id, json) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
            arguments: [project.id, project.json]
        )
    }

    /// Deletes the project and, by cascade, every session of it.
    public func deleteProject(id: String) throws {
        try db.execute(sql: "DELETE FROM project WHERE id = ?", arguments: [id])
    }

    /// Inserts or rewrites the session in place; throws when its project isn't stored.
    public func upsertSession(_ session: StoredSession) throws {
        try db.execute(
            sql: """
                INSERT INTO session (id, projectID, json) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET projectID = excluded.projectID, json = excluded.json
                """,
            arguments: [session.id, session.projectID, session.json]
        )
    }

    public func deleteSession(id: String) throws {
        try db.execute(sql: "DELETE FROM session WHERE id = ?", arguments: [id])
    }

    public func setSidebar(_ json: Data) throws {
        try db.execute(
            sql: "INSERT INTO sidebar (id, json) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
            arguments: [json]
        )
    }

    /// Every project, in id order.
    public func projects() throws -> [StoredProject] {
        try Row.fetchAll(db, sql: "SELECT id, json FROM project ORDER BY id").map { row in
            StoredProject(id: row["id"], json: row["json"])
        }
    }

    /// Every session, in id order.
    public func sessions() throws -> [StoredSession] {
        try Row.fetchAll(db, sql: "SELECT id, projectID, json FROM session ORDER BY id").map { row in
            StoredSession(id: row["id"], projectID: row["projectID"], json: row["json"])
        }
    }

    public func sidebar() throws -> Data? {
        try Data.fetchOne(db, sql: "SELECT json FROM sidebar WHERE id = 1")
    }
}
