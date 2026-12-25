import Foundation
import GRDB
@testable import PercolatorStore
import Testing

/// Open-time check + restore, and daily backup rotation (#868).
@Suite(.timeLimit(.minutes(1))) struct DatabaseMaintenanceTests {
    static let day: TimeInterval = 24 * 60 * 60
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func makeDatabase(_ url: URL, marker: String) throws -> DaemonDatabase {
        let database = try DaemonDatabase.open(at: url)
        let store = ConversationStore(database)
        _ = try store.openConversation(
            for: ConversationOwner(agentID: "h:a", sessionID: "h:s", projectID: "h:p", provider: "claude"), newID: marker, at: now
        )
        return database
    }

    static func conversationIDs(_ database: DaemonDatabase) throws -> [String] {
        try database.pool.read { try String.fetchAll($0, sql: "SELECT id FROM conversation ORDER BY id") }
    }

    /// #1515: a daemon closing its connections holds the file's exclusive lock while the next one opens: the open waits
    /// for it instead of failing with `SQLITE_BUSY`, which left that daemon memory-only with no projects.
    @Test func anOpenWaitsForALockAnotherConnectionHolds() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        try Self.makeDatabase(url, marker: "kept").pool.close()
        var exclusive = Configuration()
        exclusive.prepareDatabase { try $0.execute(sql: "PRAGMA locking_mode = EXCLUSIVE") }
        let holder = try DatabaseQueue(path: url.path, configuration: exclusive)
        try holder.write { try $0.execute(sql: "UPDATE conversation SET id = id") }
        #expect(throws: DatabaseError.self, "the file is locked") {
            try DatabaseQueue(path: url.path).read { try $0.tableExists("conversation") }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { try? holder.close() }

        let (database, recovery) = try DaemonDatabase.openRecovering(at: url, backups: dir.url.appending(path: "backups"), now: Self.now)
        #expect(recovery == nil)
        #expect(try Self.conversationIDs(database) == ["kept"])
        // The pool's own connections wait too, not only the check before it.
        #expect(try database.pool.read { try Int.fetchOne($0, sql: "PRAGMA busy_timeout") ?? 0 } >= 5000)
        #expect(try database.pool.writeWithoutTransaction { try Int.fetchOne($0, sql: "PRAGMA busy_timeout") } == 5000)
        try database.close()
    }

    @Test func aSoundFileOpensUntouched() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        try Self.makeDatabase(url, marker: "kept").pool.close()

        let (database, recovery) = try DaemonDatabase.openRecovering(at: url, backups: dir.url.appending(path: "backups"), now: Self.now)
        #expect(recovery == nil)
        #expect(try Self.conversationIDs(database) == ["kept"])
    }

    /// A file SQLite can't open for another reason (permissions here; a lock, fd limit or full disk alike) is not damage:
    /// the open throws and the file stays where it is, never swapped for an older backup.
    @Test func anUnopenableSoundFileIsNotRecovered() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try Self.makeDatabase(url, marker: "kept")
        try BackupRotation.backUp(database, into: backups, now: Self.now.addingTimeInterval(-Self.day))
        try database.pool.close()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }

        #expect(throws: (any Error).self) { try DaemonDatabase.openRecovering(at: url, backups: backups, now: Self.now) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        #expect(!names.contains { $0.hasPrefix("corrupt-") })
    }

    /// A backup cut short (the daemon exited mid-copy) never takes the day's name: today stays due, no good one rotates out.
    @Test func anInterruptedBackupLeavesTodayDue() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let backups = dir.url.appending(path: "backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        // What a killed VACUUM INTO leaves behind.
        let partial = BackupRotation.partialName(for: Self.now)
        try Data("half".utf8).write(to: backups.appending(path: partial))
        #expect(BackupRotation.isDue(in: backups, now: Self.now))
        #expect(BackupRotation.backups(in: backups).isEmpty)

        let database = try Self.makeDatabase(dir.url.appending(path: "d.sqlite"), marker: "kept")
        #expect(try BackupRotation.backUp(database, into: backups, now: Self.now) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path) == [BackupRotation.name(for: Self.now)])
    }

    @Test func aCorruptFileIsKeptAsideAndTheNewestGoodBackupRestored() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let backups = dir.url.appending(path: "backups")
        let old = try Self.makeDatabase(dir.url.appending(path: "old.sqlite"), marker: "older")
        try BackupRotation.backUp(old, into: backups, now: Self.now.addingTimeInterval(-2 * Self.day))
        let newer = try Self.makeDatabase(dir.url.appending(path: "new.sqlite"), marker: "newer")
        try BackupRotation.backUp(newer, into: backups, now: Self.now.addingTimeInterval(-Self.day))
        // The newest backup is itself damaged: it is skipped for the older one.
        try Data("garbage".utf8).write(to: backups.appending(path: BackupRotation.name(for: Self.now)))
        try Data("not sqlite".utf8).write(to: url)

        let (database, recovery) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Self.now)
        guard case let .restored(backup, damaged)? = recovery else { Issue.record("no restore: \(String(describing: recovery))"); return }
        #expect(backup.lastPathComponent == BackupRotation.name(for: Self.now.addingTimeInterval(-Self.day)))
        #expect(try Self.conversationIDs(database) == ["newer"])
        #expect(try Data(contentsOf: damaged) == Data("not sqlite".utf8))
        #expect(damaged.lastPathComponent.hasPrefix("corrupt-"))
    }

    /// A restored queue never sends itself: the flag a drain wrote for its own restart is dropped (#1002).
    @Test func aRestoredPromptQueueLosesItsResumeFlag() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try Self.makeDatabase(dir.url.appending(path: "old.sqlite"), marker: "kept")
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Data("{}".utf8)))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Data("{}".utf8)))
            try tx.upsertPromptQueue(agentID: "h:a", sessionID: "h:s", json: Data(#"{"queue":1,"resume":true}"#.utf8))
            try tx.upsertPromptQueue(agentID: "h:b", sessionID: "h:s", json: Data("junk".utf8))
        }
        try BackupRotation.backUp(database, into: backups, now: Self.now.addingTimeInterval(-Self.day))
        try Data("not sqlite".utf8).write(to: url)

        let (restored, _) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Self.now)
        try restored.read { (tx: DaemonTransaction) throws in
            #expect(try tx.promptQueue(agentID: "h:a") == Data(#"{"queue":1}"#.utf8))
            #expect(try tx.promptQueue(agentID: "h:b") == Data("junk".utf8))
        }
    }

    /// #1590: an old queue would push commits removed or landed since.
    @Test func aRestoredBackupHasNoMergeQueue() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let backups = dir.url.appending(path: "backups")
        let database = try Self.makeDatabase(dir.url.appending(path: "old.sqlite"), marker: "kept")
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Data("{}".utf8)))
            try tx.upsertMergeQueue(projectID: "h:p", json: Data("{}".utf8))
            try tx.upsertMergeQueueEntry(id: "e", projectID: "h:p", json: Data("{}".utf8))
        }
        try BackupRotation.backUp(database, into: backups, now: Self.now.addingTimeInterval(-Self.day))
        try Data("not sqlite".utf8).write(to: url)

        let (restored, _) = try DaemonDatabase.openRecovering(at: url, backups: backups, now: Self.now)
        try restored.read { (tx: DaemonTransaction) throws in
            #expect(try tx.projects().map(\.id) == ["h:p"])
            #expect(try tx.mergeQueue(projectID: "h:p") == nil)
            #expect(try tx.mergeQueueEntries(projectID: "h:p").isEmpty)
        }
    }

    @Test func aCorruptFileWithoutBackupsStartsEmpty() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        try Data("not sqlite".utf8).write(to: url)
        // Its WAL companion goes aside with it (left, it would sit beside the new file).
        try Data("wal".utf8).write(to: URL(fileURLWithPath: url.path + "-wal"))

        let (database, recovery) = try DaemonDatabase.openRecovering(at: url, backups: dir.url.appending(path: "backups"), now: Self.now)
        guard case .startedEmpty(let damaged)? = recovery else { Issue.record("expected empty start"); return }
        #expect(FileManager.default.fileExists(atPath: damaged.path))
        // Moved beside it (the check's read-write open may have reset its contents: only the main file is kept as is).
        #expect(FileManager.default.fileExists(atPath: damaged.path + "-wal"))
        #expect(try Data(contentsOf: damaged) == Data("not sqlite".utf8))
        #expect(try Self.conversationIDs(database).isEmpty)
    }

    /// A newer daemon's file is sound: refused, never moved aside or replaced.
    @Test func aNewerSchemaIsRefusedNotRecovered() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        var future = Schema.migrator
        future.registerMigration("999-future") { try $0.execute(sql: "CREATE TABLE future (id INTEGER PRIMARY KEY)") }
        try DaemonDatabase.open(at: url, migrator: future).pool.close()

        #expect(throws: DaemonDatabaseError.newerSchema(unknownMigrations: ["999-future"])) {
            try DaemonDatabase.openRecovering(at: url, backups: dir.url.appending(path: "backups"), now: Self.now)
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "backups").path))
    }

    @Test func rotationKeepsTheNewestThreeAndOnePerDay() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let backups = dir.url.appending(path: "backups")
        let database = try Self.makeDatabase(dir.url.appending(path: "d.sqlite"), marker: "x")
        #expect(BackupRotation.isDue(in: backups, now: Self.now))

        for offset in 0..<5 {
            try BackupRotation.backUp(database, into: backups, now: Self.now.addingTimeInterval(Double(offset) * Self.day))
        }
        #expect(try BackupRotation.backUp(database, into: backups, now: Self.now.addingTimeInterval(4 * Self.day + 60)) == nil)

        let names = BackupRotation.backups(in: backups).map(\.lastPathComponent)
        #expect(names == (2...4).reversed().map { BackupRotation.name(for: Self.now.addingTimeInterval(Double($0) * Self.day)) })
        let lastDay = Self.now.addingTimeInterval(4 * Self.day)
        #expect(!BackupRotation.isDue(in: backups, now: lastDay))
        #expect(BackupRotation.isDue(in: backups, now: lastDay.addingTimeInterval(Self.day)))
    }
}
