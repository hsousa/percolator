import Foundation
import GRDB

/// The daemon database (ADR 0026): one SQLite file under `PercolatorHome`, WAL (`DatabasePool`: one writer, concurrent
/// readers). The only module importing GRDB: its types never appear in this module's public API.
public struct DaemonDatabase: Sendable {
    let pool: DatabasePool

    /// Opens (creating if absent) the database at `url` and runs `migrator`'s pending migrations. A file holding a
    /// migration this build doesn't know (a newer daemon wrote it) throws `newerSchema` before any migration or row
    /// write (opening still sets WAL mode, which a newer daemon's file already has): the daemon then runs without the
    /// database. Never `eraseDatabaseOnSchemaChange`.
    public static func open(at url: URL) throws -> DaemonDatabase {
        try open(at: url, migrator: Schema.migrator)
    }

    static func open(at url: URL, migrator: DatabaseMigrator) throws -> DaemonDatabase {
        let pool = try DatabasePool(path: url.path)
        do {
            let unknown = try pool.read { db in
                try migrator.appliedIdentifiers(db).subtracting(migrator.migrations).sorted()
            }
            guard unknown.isEmpty else { throw DaemonDatabaseError.newerSchema(unknownMigrations: unknown) }
            try migrator.migrate(pool)
        } catch {
            // The open's own error, never a close failure's.
            try? pool.close()
            throw error
        }
        return DaemonDatabase(pool: pool)
    }

    /// A consistent copy at `destination` (`VACUUM INTO`, which refuses an existing file), checked with
    /// `PRAGMA integrity_check` before it counts as a backup; a copy failing midway or failing the check is deleted.
    /// Runs on a reader (its own read snapshot), so writes go on meanwhile.
    public func backup(to destination: URL) throws {
        let existed = FileManager.default.fileExists(atPath: destination.path)
        do {
            // Outside a transaction: VACUUM refuses to run inside one.
            try pool.unsafeRead { db in
                try db.execute(sql: "VACUUM INTO ?", arguments: [destination.path])
            }
        } catch {
            if !existed { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        try Self.checkIntegrity(of: destination)
    }

    /// Throws unless `copy` opens and `PRAGMA integrity_check` answers `ok`; deletes `copy` when it throws.
    static func checkIntegrity(of copy: URL) throws {
        do {
            let problems = try DatabaseQueue(path: copy.path, configuration: readOnly).read { db in
                try String.fetchAll(db, sql: "PRAGMA integrity_check")
            }
            guard problems == ["ok"] else { throw DaemonDatabaseError.backupCorrupt(problems) }
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    static var readOnly: Configuration {
        var configuration = Configuration()
        configuration.readonly = true
        return configuration
    }
}

public enum DaemonDatabaseError: Error, Equatable, Sendable {
    /// The file has migrations this build doesn't know: a newer daemon wrote it.
    case newerSchema(unknownMigrations: [String])
    /// `PRAGMA integrity_check` rows of a backup copy that isn't `ok`.
    case backupCorrupt([String])
}

/// The numbered migrations, in order. Append only: a shipped migration is never edited, renamed or removed.
enum Schema {
    static var migrator: DatabaseMigrator {
        DatabaseMigrator()
    }
}
