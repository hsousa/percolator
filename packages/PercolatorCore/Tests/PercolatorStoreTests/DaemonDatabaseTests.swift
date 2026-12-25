import Foundation
import GRDB
@testable import PercolatorStore
import Testing

/// The GRDB spike's checks (#998, ADR 0026): system SQLite FTS5, WAL pool reads beside a write, the newer-schema
/// refusal, `VACUUM INTO` backups.
@Suite(.timeLimit(.minutes(1))) struct DaemonDatabaseTests {
    static func migrator(_ ids: [String]) -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        for id in ids {
            migrator.registerMigration(id) { db in
                try db.execute(sql: "CREATE TABLE \"t_\(id)\" (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
            }
        }
        return migrator
    }

    static func tableNames(_ database: DaemonDatabase) throws -> Set<String> {
        try database.pool.read { db in
            Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 't\\_%' ESCAPE '\\'"))
        }
    }

    @Test func opensInWALModeAndRunsMigrations() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1", "v2"]))
        let mode = try database.pool.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(mode == "wal")
        #expect(try Self.tableNames(database) == ["t_v1", "t_v2"])
    }

    /// #1240: a database from before site approval went keeps no saved site decisions.
    @Test func openingDropsTheBrowserGrantsOfAnOlderDatabase() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let old = try DatabaseQueue(path: url.path)
        try Schema.migrator.migrate(old, upTo: "4-agent-logs")
        try old.write { try $0.execute(sql: #"INSERT INTO browserGrant (owner, id, json) VALUES ('/p', 'a.com', '"allow"')"#) }
        try old.close()

        let database = try DaemonDatabase.open(at: url)
        #expect(try database.pool.read { try $0.tableExists("browserGrant") } == false)
        #expect(try database.pool.read { try $0.tableExists("device") })
    }

    /// #1590: an older database gains the merge queue's tables and keeps its rows.
    @Test func openingAnOlderDatabaseAddsTheMergeQueue() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let old = try DatabaseQueue(path: url.path)
        try Schema.migrator.migrate(old, upTo: "7-agent-notes")
        #expect(try old.read { try $0.tableExists("mergeQueue") } == false)
        try old.write { try $0.execute(sql: "INSERT INTO project (id, json) VALUES ('h:p', '{}')") }
        try old.close()

        let database = try DaemonDatabase.open(at: url)
        try database.write { try $0.upsertMergeQueueEntry(id: "e", projectID: "h:p", json: Data("{}".utf8)) }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.projects().map(\.id) == ["h:p"])
            #expect(try tx.mergeQueueEntries(projectID: "h:p").map(\.id) == ["e"])
        }
    }

    @Test func publicOpenUsesTheSchemaMigrator() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        _ = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
        #expect(FileManager.default.fileExists(atPath: dir.url.appending(path: "d.sqlite").path))
    }

    @Test func refusesAFileWithAnUnknownNewerMigrationWithoutWriting() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        try DaemonDatabase.open(at: url, migrator: Self.migrator(["v1", "v2"])).pool.close()

        // An older build knows v1 only, and would add v1b: it must neither run v1b nor touch v2.
        #expect(throws: DaemonDatabaseError.newerSchema(unknownMigrations: ["v2"])) {
            try DaemonDatabase.open(at: url, migrator: Self.migrator(["v1", "v1b"]))
        }
        let reopened = try DaemonDatabase.open(at: url, migrator: Self.migrator(["v1", "v2"]))
        #expect(try Self.tableNames(reopened) == ["t_v1", "t_v2"])
    }

    @Test func openFailsInAMissingDirectory() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        #expect(throws: (any Error).self) {
            try DaemonDatabase.open(at: dir.url.appending(path: "absent/d.sqlite"), migrator: Self.migrator(["v1"]))
        }
    }

    @Test func fts5WorksOnTheSystemSQLite() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator([]))
        let hits = try database.pool.write { db in
            try db.execute(sql: "CREATE VIRTUAL TABLE search USING fts5(body, tokenize = 'trigram')")
            try db.execute(sql: "INSERT INTO search (body) VALUES ('the daemon owns the database'), ('nothing here')")
            return try String.fetchAll(db, sql: "SELECT body FROM search WHERE search MATCH 'datab'")
        }
        #expect(hits == ["the daemon owns the database"])
    }

    /// A reader sees the last committed state while a write transaction is still open (WAL), and the write's rows once
    /// it commits.
    @Test func poolReadsProceedBesideAnOpenWrite() async throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let path = dir.url.appending(path: "d.sqlite").path
        let database = try DaemonDatabase.open(at: URL(fileURLWithPath: path), migrator: Self.migrator(["v1"]))
        try await database.pool.write { try $0.execute(sql: "INSERT INTO t_v1 (body) VALUES ('committed')") }
        let reader = try DatabaseQueue(path: path, configuration: DaemonDatabase.readOnly)

        let readDuringWrite = try await database.pool.write { db in
            try db.execute(sql: "INSERT INTO t_v1 (body) VALUES ('pending')")
            // Another connection reads while this transaction holds the writer: WAL never blocks it.
            return try reader.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t_v1") }
        }
        #expect(readDuringWrite == 1)
        let afterCommit = try await database.pool.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t_v1") }
        #expect(afterCommit == 2)
    }

    @Test func backupCopiesAConsistentCheckedDatabase() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1"]))
        try database.pool.write { try $0.execute(sql: "INSERT INTO t_v1 (body) VALUES ('a'), ('b')") }
        let copy = dir.url.appending(path: "backup.sqlite")

        try database.backup(to: copy)

        let rows = try DatabaseQueue(path: copy.path, configuration: DaemonDatabase.readOnly).read { db in
            try String.fetchAll(db, sql: "SELECT body FROM t_v1 ORDER BY id")
        }
        #expect(rows == ["a", "b"])
    }

    /// A copy that isn't a sound database never counts as a backup: the check throws and deletes it.
    @Test(arguments: [false, true]) func integrityCheckDeletesADamagedCopy(pageDamage: Bool) throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let copy = dir.url.appending(path: "backup.sqlite")
        if pageDamage {
            let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1"]))
            try database.pool.write { db in
                try db.execute(sql: "CREATE INDEX t_v1_body ON t_v1 (body)")
                try db.execute(sql: "INSERT INTO t_v1 (body) VALUES ('marker-a')")
            }
            try database.backup(to: copy)
            // One byte of one copy of the value (the table's or the index's): the two disagree, the file still opens.
            var bytes = try Data(contentsOf: copy)
            let marker = try #require(bytes.firstRange(of: Data("marker-a".utf8)))
            bytes[marker.upperBound - 1] = UInt8(ascii: "b")
            try bytes.write(to: copy)
        } else {
            try Data("not a database at all, just text".utf8).write(to: copy)
        }

        // Damaged pages: the check runs and reports them. Not a database: opening it fails.
        let error = #expect(throws: (any Error).self) { try DaemonDatabase.checkIntegrity(of: copy) }
        if case .backupCorrupt(let problems)? = error as? DaemonDatabaseError {
            #expect(pageDamage && !problems.isEmpty)
        } else {
            #expect(!pageDamage, "page damage should be reported, got \(String(describing: error))")
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// A copy that fails midway leaves nothing behind (a retry to the same name would hit "already exists").
    @Test func aFailedBackupLeavesNoFile() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1"]))
        let copy = dir.url.appending(path: "absent/backup.sqlite")

        #expect(throws: (any Error).self) { try database.backup(to: copy) }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// The copy runs on a reader: a write committed while it runs isn't blocked behind it, and the copy holds the
    /// snapshot it started from or later, never a torn state.
    @Test func backupLeavesTheWriterFree() async throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1"]))
        let copy = dir.url.appending(path: "backup.sqlite")
        try await database.pool.write { db in
            // The writer stays held for the whole backup: if the backup needed it, this would deadlock.
            try database.backup(to: copy)
            try db.execute(sql: "INSERT INTO t_v1 (body) VALUES ('after')")
        }
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func backupRefusesAnExistingDestination() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"), migrator: Self.migrator(["v1"]))
        let copy = dir.url.appending(path: "backup.sqlite")
        try Data("keep".utf8).write(to: copy)

        #expect(throws: (any Error).self) { try database.backup(to: copy) }
        #expect(try Data(contentsOf: copy) == Data("keep".utf8))
    }
}
