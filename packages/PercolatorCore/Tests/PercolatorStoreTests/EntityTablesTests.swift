import Foundation
import GRDB
import Testing

@_spi(Testing) @testable import PercolatorStore

@Suite(.timeLimit(.minutes(1))) struct EntityTablesTests {
    private func row(_ id: String, owner: String = "", _ json: String = "1") -> EntityRow {
        EntityRow(owner: owner, id: id, json: Data(json.utf8))
    }

    @Test func rowsKeepTheirFirstWriteOrderAcrossReopen() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let first = try DaemonDatabase.open(at: url)
        try first.writeEntities { writer in
            try writer.put(row("b"), in: .device)
            try writer.put(row("a"), in: .device)
            try writer.put(row("b", "2"), in: .device)
        }
        try first.close()
        let again = try DaemonDatabase.open(at: url)
        #expect(try again.entities(.device) == [row("b", "2"), row("a")])
    }

    @Test func ownerScopesReadsDeletesAndReplaces() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite"))
        try database.writeEntities { writer in
            try writer.put(row("s", owner: "/a"), in: .browserGrant)
            try writer.put(row("s", owner: "/b"), in: .browserGrant)
        }
        try database.writeEntities { try $0.replace(.browserGrant, owner: "/a", with: [row("t", owner: "/a")]) }
        #expect(try database.entities(.browserGrant, owner: "/a") == [row("t", owner: "/a")])
        try database.writeEntities { try $0.delete(.browserGrant, owner: "/b", id: "s") }
        #expect(try database.entities(.browserGrant) == [row("t", owner: "/a")])
        try database.writeEntities { try $0.replace(.browserGrant, with: []) }
        #expect(try database.entities(.browserGrant).isEmpty)
    }

    @Test func aThrowingWriteLeavesNothing() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite"))
        try database.writeEntities { try $0.put(row("kept"), in: .account) }
        try database.blockWrites(to: .retiredAccount)
        #expect(throws: (any Error).self) {
            try database.writeEntities { writer in
                try writer.replace(.account, with: [])
                try writer.put(row("x"), in: .retiredAccount)
            }
        }
        #expect(try database.entities(.account) == [row("kept")])
        try database.allowWrites(to: .retiredAccount)
        try database.writeEntities { try $0.put(row("x"), in: .retiredAccount) }
    }

    @Test func wronglyTypedValuesAreCoercedNeverACrash() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite"))
        try database.pool.write {
            try $0.execute(sql: "INSERT INTO device (owner, id, json) VALUES (x'ff00', 7, 3.5)")
        }
        let rows = try database.entities(.device)
        #expect(rows.count == 1)
        #expect(rows.first?.id == "7")
        #expect(rows.first?.json == Data("3.5".utf8))
    }

    @Test func everyTableExists() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite"))
        for table in EntityTable.allCases {
            #expect(try database.entities(table).isEmpty)
        }
    }
}

/// The database holds what the 0600 state files held (#1003): devices, grants, accounts.
@Suite(.timeLimit(.minutes(1))) struct DatabasePrivacyTests {
    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test func theDatabaseAndItsCompanionsArePrivate() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let database = try DaemonDatabase.open(at: url)
        try database.writeEntities { try $0.put(EntityRow(id: "a", json: Data()), in: .device) }
        for suffix in ["", "-wal", "-shm"] {
            #expect(try mode(URL(fileURLWithPath: url.path + suffix)) == 0o600, "\(suffix)")
        }
    }

    @Test func anExistingReadableDatabaseIsTightened() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        try DaemonDatabase.open(at: url).close()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let database = try DaemonDatabase.open(at: url)
        #expect(try mode(url) == 0o600)
        try database.close()
    }

    @Test func backupsArePrivate() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "daemon.sqlite"))
        let backups = dir.url.appending(path: "backups")
        let made = try #require(try BackupRotation.backUp(database, into: backups, now: Date(timeIntervalSince1970: 0)))
        #expect(try mode(made) == 0o600)
        #expect(try mode(backups) == 0o700)
    }

    /// A revocation after the backup must not come back with it.
    @Test func aRestoredBackupForgetsDevicesAndAllowGrants() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try DaemonDatabase.open(at: url)
        let denied = EntityRow(owner: "/p", id: "no.com", json: EntityTable.deniedGrant)
        try database.writeEntities { writer in
            try writer.put(EntityRow(id: "d-1", json: Data("{}".utf8)), in: .device)
            try writer.put(EntityRow(owner: "/p", id: "yes.com", json: Data(#""allow""#.utf8)), in: .browserGrant)
            try writer.put(denied, in: .browserGrant)
            try writer.put(EntityRow(id: "work", json: Data("{}".utf8)), in: .account)
        }
        _ = try BackupRotation.backUp(database, into: backups, now: Date(timeIntervalSince1970: 0))
        try database.close()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try Data(repeating: 7, count: 8192).write(to: url)

        let (restored, recovery) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Date(timeIntervalSince1970: 90_000))
        guard case .restored = recovery else {
            Issue.record("not restored: \(String(describing: recovery))")
            return
        }
        #expect(try restored.entities(.device).isEmpty)
        #expect(try restored.entities(.browserGrant) == [denied])
        #expect(try restored.entities(.account).map(\.id) == ["work"])
        #expect(try mode(url) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".restoring"))
        // The backup itself is left as it was.
        let kept = try #require(BackupRotation.backups(in: backups).first)
        #expect(try DatabaseQueue(path: kept.path).read { try Int.fetchOne($0, sql: "SELECT count(*) FROM device") } == 1)
    }

    /// A removed project's row keeps its trust, which a re-add restores: trust revoked since the backup must not return.
    @Test func aRestoredBackupForgetsRememberedTrust() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try DaemonDatabase.open(at: url)
        try database.writeEntities { writer in
            let trusted = #"{"name":"P","trustedConfigHash":"a","trustedLocalHash":"b"}"#
            try writer.put(EntityRow(id: "/p", json: Data(trusted.utf8)), in: .rememberedProject)
            try writer.put(EntityRow(id: "/bad", json: Data("not json".utf8)), in: .rememberedProject)
        }
        try damage(database, at: url, backingUpInto: backups)

        let (restored, _) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Date(timeIntervalSince1970: 90_000))
        #expect(try restored.entities(.rememberedProject) == [EntityRow(id: "/p", json: Data(#"{"name":"P"}"#.utf8))])
    }

    /// A live project row (#1001) holds the same trust hashes: revoked since the backup, they must not return either.
    /// The rest of the row (and its sessions) stays.
    @Test func aRestoredBackupForgetsProjectTrust() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try DaemonDatabase.open(at: url)
        try database.write { tx in
            let trusted = #"{"name":"P","trustedConfigHash":"a","trustedLocalHash":"b"}"#
            try tx.upsertProject(StoredProject(id: "h:p", json: Data(trusted.utf8)))
            try tx.upsertProject(StoredProject(id: "h:bad", json: Data("not json".utf8)))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Data("{}".utf8)))
        }
        try damage(database, at: url, backingUpInto: backups)

        let (restored, _) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Date(timeIntervalSince1970: 90_000))
        // A row that isn't JSON holds no readable trust: left as it is (a delete would cascade its sessions).
        #expect(try restored.read { try $0.projects() } == [
            StoredProject(id: "h:bad", json: Data("not json".utf8)), StoredProject(id: "h:p", json: Data(#"{"name":"P"}"#.utf8)),
        ])
        #expect(try restored.read { try $0.sessions() }.map(\.id) == ["h:s"])
    }

    /// The damaged file stays until its replacement is ready, so a failed recovery is retried, never an empty database.
    @Test func aRestoreThatFailsLeavesTheDamagedFileInPlace() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try DaemonDatabase.open(at: url)
        try database.writeEntities { try $0.put(EntityRow(id: "d-1", json: Data("{}".utf8)), in: .device) }
        // The trigger travels with the backup: scrubbing its devices fails.
        try database.blockWrites(to: .device)
        try damage(database, at: url, backingUpInto: backups)
        let damaged = try Data(contentsOf: url)

        for _ in 0..<2 {
            #expect(throws: (any Error).self) {
                try DaemonDatabase.openRecovering(at: url, backups: backups, now: Date(timeIntervalSince1970: 90_000))
            }
            #expect(try Data(contentsOf: url) == damaged)
        }
    }

    /// An exit between moving the damaged file away and moving the scrubbed copy in.
    @Test func anInterruptedRestoreIsFinishedAtTheNextOpen() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try DaemonDatabase.open(at: url)
        try database.writeEntities { try $0.put(EntityRow(id: "work", json: Data("{}".utf8)), in: .account) }
        let backup = try #require(try BackupRotation.backUp(database, into: backups, now: Date(timeIntervalSince1970: 0)))
        try database.close()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try FileManager.default.copyItem(atPath: backup.path, toPath: url.path + ".restored")
        let damaged = backups.appending(path: "corrupt-1970-01-02T010000.sqlite")
        try Data("damaged".utf8).write(to: damaged)

        let (restored, recovery) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Date(timeIntervalSince1970: 90_000))
        #expect(try restored.entities(.account).map(\.id) == ["work"])
        guard case .restored(_, let reported) = recovery else {
            Issue.record("not reported: \(String(describing: recovery))")
            return
        }
        #expect(reported.lastPathComponent == damaged.lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".restored"))
    }

    @Test func aSoundDatabaseDropsAStagedCopy() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "daemon.sqlite")
        try DaemonDatabase.open(at: url).close()
        try Data("stale".utf8).write(to: URL(fileURLWithPath: url.path + ".restored"))
        let (database, recovery) = try DaemonDatabase.openRecovering(at: url, backups: dir.url.appending(path: "backups"), now: Date())
        #expect(recovery == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".restored"))
        try database.close()
    }

    /// Backs `database` up, closes it and overwrites it with junk.
    private func damage(_ database: DaemonDatabase, at url: URL, backingUpInto backups: URL) throws {
        _ = try BackupRotation.backUp(database, into: backups, now: Date(timeIntervalSince1970: 0))
        try database.close()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try Data(repeating: 7, count: 8192).write(to: url)
    }
}
