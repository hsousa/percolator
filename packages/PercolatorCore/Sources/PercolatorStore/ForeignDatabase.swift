import Foundation
internal import GRDB

/// Another program's SQLite file, read only (#1728: Codex's thread list). Never the daemon's own, and never written.
public enum ForeignDatabase {
    /// How long a lock its owner holds is waited for.
    static let busyTimeout: TimeInterval = 1

    /// `sql`'s rows, every value as text (nil for NULL and blobs). Throws when the file, a table or a column isn't there.
    public static func rows(at url: URL, sql: String) throws -> [[String?]] {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(busyTimeout)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in
            try Row.fetchAll(db, sql: sql).map { row in row.databaseValues.map(text) }
        }
    }

    /// Test seam: makes another program's file at `url` with `sql` (Core's tests never import GRDB).
    @_spi(Testing) public static func create(at url: URL, sql: String) throws {
        let queue = try DatabaseQueue(path: url.path)
        try queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: sql)
        }
        try queue.close()
    }

    private static func text(_ value: DatabaseValue) -> String? {
        switch value.storage {
        case .null, .blob: nil
        case .int64(let number): String(number)
        case .double(let number): String(number)
        case .string(let string): string
        }
    }
}
