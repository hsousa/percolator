import Foundation
internal import GRDB

/// The daemon database (ADR 0026): one SQLite file under `PercolatorHome`, WAL (`DatabasePool`: one writer, concurrent
/// readers). The only module importing GRDB: its types never appear in this module's public API.
///
/// A final class, not a struct holding the pool: a client lays out a struct's stored properties, so a `DatabasePool`
/// field would make every importing module load GRDB, whose SQL operators then slow type-checking there (#998, #868).
/// `internal import GRDB` keeps the rest of GRDB out.
public final class DaemonDatabase: Sendable {
    let pool: DatabasePool

    init(pool: DatabasePool) {
        self.pool = pool
    }

    /// Opens (creating if absent) the database at `url` and runs `migrator`'s pending migrations. A file holding a
    /// migration this build doesn't know (a newer daemon wrote it) throws `newerSchema` before any migration or row
    /// write (opening still sets WAL mode, which a newer daemon's file already has): the daemon then runs without the
    /// database. Never `eraseDatabaseOnSchemaChange`.
    public static func open(at url: URL) throws -> DaemonDatabase {
        try open(at: url, migrator: Schema.migrator)
    }

    static func open(at url: URL, migrator: DatabaseMigrator) throws -> DaemonDatabase {
        // Before SQLite opens it: the WAL companions take the database file's mode.
        try makePrivate(url)
        let pool = try DatabasePool(path: url.path, configuration: waiting)
        do {
            let applied = try pool.read { try migrator.appliedIdentifiers($0) }
            let unknown = applied.subtracting(migrator.migrations).sorted()
            guard unknown.isEmpty else { throw DaemonDatabaseError.newerSchema(unknownMigrations: unknown) }
            try migrator.migrate(pool)
        } catch {
            // The open's own error, never a close failure's.
            try? pool.close()
            throw error
        }
        // Best effort: a vacuum that fails (a full disk) leaves a working, migrated file.
        try? vacuumIfMostlyFree(pool)
        return DaemonDatabase(pool: pool)
    }

    /// Gives free pages back when at least `vacuumFreeShare` of the file is free (a migration that rewrote rows, #1278,
    /// or big deletes). Checked at every open, so a vacuum an exit cut short runs at the next one.
    static func vacuumIfMostlyFree(_ pool: DatabasePool) throws {
        let (free, pages) = try pool.read { db in
            (try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0, try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0)
        }
        guard pages > 0, Double(free) >= Double(pages) * vacuumFreeShare else { return }
        try pool.writeWithoutTransaction { db in
            if try db.tableExists("search") { try db.execute(sql: "INSERT INTO search (search) VALUES ('optimize')") }
            try db.execute(sql: "VACUUM")
            // VACUUM in WAL mode writes the copy to the log: checkpoint so the file itself shrinks now.
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    static let vacuumFreeShare = 0.25

    /// 0600, like the state files it replaced (#1003: devices, grants, accounts): creates a missing file with that mode
    /// and tightens an existing one and its companions. Anything that isn't a regular file is left for the open to refuse.
    static func makePrivate(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if descriptor >= 0 { Darwin.close(descriptor) }
        for path in [url.path] + companionSuffixes.map({ url.path + $0 }) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 != 0o600 else { continue }
            guard chmod(path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
        }
    }

    /// Closes the connections; the value is unusable afterwards.
    public func close() throws {
        try pool.close()
    }

    /// Test seam: records migration `id` as applied without running anything, as a newer daemon's file would hold it.
    @_spi(Testing) public func recordForeignMigration(_ id: String) throws {
        try pool.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [id]) }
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
        try Self.makePrivate(destination)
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

    /// How long a connection waits for a lock another one holds before it fails with `SQLITE_BUSY`.
    static let busyTimeout: TimeInterval = 5

    /// THE base configuration of every connection: GRDB's default fails at once on a lock, so a daemon opening the file
    /// while the one before it still closed ran without its database (#1515).
    static var waiting: Configuration {
        var configuration = Configuration()
        configuration.busyMode = .timeout(busyTimeout)
        return configuration
    }

    static var readOnly: Configuration {
        var configuration = waiting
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
