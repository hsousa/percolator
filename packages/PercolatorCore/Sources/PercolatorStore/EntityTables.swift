import Foundation
internal import GRDB

/// A JSON-per-entity table (ADR 0026): `(owner, id, json)`, keyed by owner and id. `owner` is `""` for a table of one
/// namespace. What each daemon store keeps in it: `AGENTS.md` beside this file. A new table needs a case here and its
/// own migration in `Schema` (migrations name tables literally).
public enum EntityTable: String, CaseIterable, Sendable {
    case account, retiredAccount, accountDefault, device, hostCache, rememberedProject, browserGrant, worktreeSlot,
         trustedFiles

    /// A `browserGrant` row's `json` for a Deny: the one kind of grant a restored backup keeps (`DaemonDatabase`).
    public static let deniedGrant = Data(#""deny""#.utf8)
}

/// One row. Values read back are coerced to these types whatever the file holds: the store checks what they say.
public struct EntityRow: Sendable, Equatable {
    public var owner: String
    public var id: String
    public var json: Data

    public init(owner: String = "", id: String, json: Data) {
        self.owner = owner
        self.id = id
        self.json = json
    }
}

/// The writes of one transaction (`DaemonDatabase.writeEntities`). A class: see `DaemonDatabase` on stored GRDB types.
public final class EntityWriter {
    private let db: Database

    fileprivate init(_ db: Database) {
        self.db = db
    }

    /// Inserts `row`, or replaces the json of the row with its key (which keeps its place in the order).
    public func put(_ row: EntityRow, in table: EntityTable) throws {
        try db.execute(sql: """
            INSERT INTO \(table.rawValue) (owner, id, json) VALUES (?, ?, ?)
            ON CONFLICT (owner, id) DO UPDATE SET json = excluded.json
            """, arguments: [row.owner, row.id, row.json])
    }

    public func delete(_ table: EntityTable, owner: String = "", id: String) throws {
        try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE owner = ? AND id = ?", arguments: [owner, id])
    }

    /// Makes `rows`, in this order, all there is: in the whole table, or among `owner`'s rows.
    public func replace(_ table: EntityTable, owner: String? = nil, with rows: [EntityRow]) throws {
        if let owner {
            try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE owner = ?", arguments: [owner])
        } else {
            try db.execute(sql: "DELETE FROM \(table.rawValue)")
        }
        for row in rows { try put(row, in: table) }
    }
}

extension DaemonDatabase {
    /// The table's rows (all, or `owner`'s) in the order they were first written. Synchronous.
    public func entities(_ table: EntityTable, owner: String? = nil) throws -> [EntityRow] {
        try pool.read { db in
            let filter = owner == nil ? "" : "WHERE owner = ?"
            let rows = try Row.fetchAll(db, sql: """
                SELECT CAST(owner AS TEXT), CAST(id AS TEXT), CAST(json AS BLOB) FROM \(table.rawValue) \(filter)
                ORDER BY rowid
                """, arguments: owner.map { [$0] } ?? [])
            return rows.map { EntityRow(owner: $0[0], id: $0[1], json: $0[2]) }
        }
    }

    /// Runs `body`'s writes in one transaction: all of them, or none when it throws.
    public func writeEntities(_ body: (EntityWriter) throws -> Void) throws {
        try pool.write { try body(EntityWriter($0)) }
    }

    /// Test seam: every later write to `table` fails (reads still work), until `allowWrites`.
    @_spi(Testing) public func blockWrites(to table: EntityTable) throws {
        try pool.write { db in
            for verb in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: """
                    CREATE TRIGGER block_\(table.rawValue)_\(verb) BEFORE \(verb) ON \(table.rawValue)
                    BEGIN SELECT RAISE(ABORT, 'blocked'); END
                    """)
            }
        }
    }

    @_spi(Testing) public func allowWrites(to table: EntityTable) throws {
        try pool.write { db in
            for verb in ["INSERT", "UPDATE", "DELETE"] {
                try db.execute(sql: "DROP TRIGGER IF EXISTS block_\(table.rawValue)_\(verb)")
            }
        }
    }

    /// Test seam: every later read or write of `table` fails.
    @_spi(Testing) public func dropTable(_ table: EntityTable) throws {
        try pool.write { try $0.execute(sql: "DROP TABLE \(table.rawValue)") }
    }

    /// Test seam: `dropTable` that `unhideTable` undoes, rows kept.
    @_spi(Testing) public func hideTable(_ table: EntityTable) throws {
        try pool.write { try $0.execute(sql: "ALTER TABLE \(table.rawValue) RENAME TO hidden_\(table.rawValue)") }
    }

    @_spi(Testing) public func unhideTable(_ table: EntityTable) throws {
        try pool.write { try $0.execute(sql: "ALTER TABLE hidden_\(table.rawValue) RENAME TO \(table.rawValue)") }
    }
}
