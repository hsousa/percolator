import Foundation
internal import GRDB

/// What `DaemonDatabase.openRecovering` had to do to a file that failed its check at open.
public enum DatabaseRecovery: Sendable, Equatable {
    /// The damaged file was moved to `damaged`; `backup` was copied into its place.
    case restored(backup: URL, damaged: URL)
    /// The damaged file was moved to `damaged`; no backup passed its check, so the database started empty.
    case startedEmpty(damaged: URL)
}

extension DaemonDatabase {
    /// The database file's companions SQLite keeps beside it in WAL mode.
    static let companionSuffixes = ["-wal", "-shm"]

    /// Opens `url` like `open(at:)`, after checking an existing file (`PRAGMA quick_check`: a full `integrity_check` of
    /// a multi-GB history would hold startup for minutes). A file failing the check is moved into `backups` as
    /// `corrupt-<stamp>.sqlite` (kept, never deleted automatically) and the newest backup passing its own check replaces
    /// it; none -> a new empty file. `newerSchema` is never "recovered": it throws, file untouched.
    public static func openRecovering(at url: URL, backups: URL, now: Date) throws -> (DaemonDatabase, DatabaseRecovery?) {
        try openRecovering(at: url, backups: backups, now: now, migrator: Schema.migrator)
    }

    static func openRecovering(
        at url: URL, backups: URL, now: Date, migrator: DatabaseMigrator
    ) throws -> (DaemonDatabase, DatabaseRecovery?) {
        guard FileManager.default.fileExists(atPath: url.path), try !isSound(url) else {
            return (try open(at: url, migrator: migrator), nil)
        }
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let damaged = backups.appending(path: "corrupt-\(BackupRotation.stamp(now)).sqlite")
        try moveDatabase(at: url, to: damaged)
        for backup in BackupRotation.backups(in: backups) {
            guard (try? checkIntegrity(of: backup)) != nil else { continue }
            try FileManager.default.copyItem(at: backup, to: url)
            return (try open(at: url, migrator: migrator), .restored(backup: backup, damaged: damaged))
        }
        return (try open(at: url, migrator: migrator), .startedEmpty(damaged: damaged))
    }

    /// Whether the file at `url` passes `PRAGMA quick_check` (its WAL included). Only damage answers false (a failed
    /// check, `SQLITE_CORRUPT`, `SQLITE_NOTADB`); any other error (permissions, a lock, fd limit, full disk) throws, so
    /// a sound file is never swapped for an older backup.
    static func isSound(_ url: URL) throws -> Bool {
        do {
            var configuration = Configuration()
            // Not read-only: a WAL left by a crash must be readable, which needs the -shm file.
            configuration.readonly = false
            let queue = try DatabaseQueue(path: url.path, configuration: configuration)
            defer { try? queue.close() }
            let problems = try queue.read { try String.fetchAll($0, sql: "PRAGMA quick_check") }
            return problems == ["ok"]
        } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            return false
        }
    }

    /// Moves the file and its WAL companions; `destination`'s companions get the same suffixes.
    static func moveDatabase(at url: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: url, to: destination)
        for suffix in companionSuffixes {
            let source = URL(fileURLWithPath: url.path + suffix)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try? FileManager.default.moveItem(at: source, to: URL(fileURLWithPath: destination.path + suffix))
        }
    }
}

/// Daily backups (`VACUUM INTO`) in one folder: `daemon-YYYY-MM-DD.sqlite` (UTC day), one per day, newest `keep` kept.
public enum BackupRotation {
    public static let keep = 3
    static let prefix = "daemon-"
    static let suffix = ".sqlite"

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0
        )
    }

    public static func name(for date: Date) -> String {
        prefix + String(stamp(date).prefix(10)) + suffix
    }

    /// Where `backUp` writes before the checked copy takes `name(for:)`: a copy cut short never looks like a backup.
    static func partialName(for date: Date) -> String {
        name(for: date) + ".partial"
    }

    /// Backups in `directory`, newest first (names sort by day).
    public static func backups(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }.sorted(by: >).map { directory.appending(path: $0) }
    }

    /// Due while no backup is named for `now`'s UTC day (names, not file dates: a restored or copied file keeps its day).
    public static func isDue(in directory: URL, now: Date) -> Bool {
        !FileManager.default.fileExists(atPath: directory.appending(path: name(for: now)).path)
    }

    /// Takes today's backup of `database` into `directory` (a no-op when today's exists), then deletes all but the
    /// newest `keep`. Returns the new backup, nil when today's already existed.
    @discardableResult
    public static func backUp(_ database: DaemonDatabase, into directory: URL, now: Date) throws -> URL? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appending(path: name(for: now))
        var made: URL?
        if !FileManager.default.fileExists(atPath: destination.path) {
            let partial = directory.appending(path: partialName(for: now))
            // Copies an exit cut short go first (VACUUM INTO refuses an existing file).
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where name.hasPrefix(prefix) && name.hasSuffix(".partial") {
                try? FileManager.default.removeItem(at: directory.appending(path: name))
            }
            try database.backup(to: partial)
            try FileManager.default.moveItem(at: partial, to: destination)
            made = destination
        }
        for old in backups(in: directory).dropFirst(keep) {
            try? FileManager.default.removeItem(at: old)
        }
        return made
    }
}
