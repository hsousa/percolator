import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// The daemon database as opened once at startup (ADR 0026) and shared by every store on it (`StateStore`,
/// `ConversationLog`). Never throws: a file this build can't use leaves `database` nil and each store runs without it
/// (memory only, never writing).
struct DaemonDatabaseOpening: Sendable {
    enum Failure: Sendable, Equatable {
        /// A newer daemon's migrations (`DaemonDatabaseError.newerSchema`).
        case newerSchema([String])
        case openFailed(String)
    }

    var database: DaemonDatabase?
    var backups: URL?
    /// What the open had to do to a damaged file; nil when none.
    var recovery: DatabaseRecovery?
    var failure: Failure?
    /// The damaged file's path while the projects lost with it (`DatabaseRecovery.startedEmpty`) have no successor.
    var startedEmpty: String?

    /// What clients are told about it (`Snapshot.databaseProblem`): nil for a sound file and a restored backup (its
    /// projects are there; each agent's conversation says what was lost).
    var problem: DatabaseProblem? {
        switch failure {
        case .newerSchema: return DatabaseProblem(reason: .newerSchema)
        case .openFailed(let detail): return DatabaseProblem(reason: .openFailed, detail: detail)
        case nil: break
        }
        return startedEmpty.map { DatabaseProblem(reason: .startedEmpty, detail: $0) }
    }

    /// Beside the damaged file: its path, from the empty start until an open finds a project. Without it the next
    /// restart would show a plain empty list (#1515).
    private static func startedEmpty(_ recovery: DatabaseRecovery?, database: DaemonDatabase, backups: URL) -> String? {
        let marker = backups.appending(path: "started-empty")
        do {
            if case .startedEmpty(let damaged) = recovery {
                try Data(damaged.path.utf8).write(to: marker, options: .atomic)
                return damaged.path
            }
            guard FileManager.default.fileExists(atPath: marker.path) else { return nil }
            guard try database.read({ try $0.projects() }).isEmpty else {
                try FileManager.default.removeItem(at: marker)
                return nil
            }
            return String(decoding: try Data(contentsOf: marker), as: UTF8.self)
        } catch {
            logger.error("Empty-start marker: \(error.localizedDescription, privacy: .public)")
            if case .startedEmpty(let damaged) = recovery { return damaged.path }
            return nil
        }
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "database")

    /// `DaemonDatabase.openRecovering` at `paths.databaseFile`, backups in `paths.databaseBackupsRoot`. The root must
    /// exist (`Daemon.claimHome` makes it).
    static func open(paths: PercolatorPaths, now: Date) -> DaemonDatabaseOpening {
        let backups = paths.databaseBackupsRoot
        do {
            let (database, recovery) = try DaemonDatabase.openRecovering(at: paths.databaseFile, backups: backups, now: now)
            return DaemonDatabaseOpening(
                database: database, backups: backups, recovery: recovery,
                startedEmpty: startedEmpty(recovery, database: database, backups: backups)
            )
        } catch DaemonDatabaseError.newerSchema(let unknown) {
            logger.error("Database off (memory only): a newer daemon's migrations \(unknown, privacy: .public)")
            return DaemonDatabaseOpening(failure: .newerSchema(unknown))
        } catch {
            logger.error("Database off (memory only): \(error.localizedDescription, privacy: .public)")
            return DaemonDatabaseOpening(failure: .openFailed(error.localizedDescription))
        }
    }
}
