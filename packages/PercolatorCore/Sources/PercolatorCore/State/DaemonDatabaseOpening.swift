import Foundation
import os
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

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "database")

    /// `DaemonDatabase.openRecovering` at `paths.databaseFile`, backups in `paths.databaseBackupsRoot`. The root must
    /// exist (`Daemon.claimHome` makes it).
    static func open(paths: PercolatorPaths, now: Date) -> DaemonDatabaseOpening {
        let backups = paths.databaseBackupsRoot
        do {
            let (database, recovery) = try DaemonDatabase.openRecovering(at: paths.databaseFile, backups: backups, now: now)
            return DaemonDatabaseOpening(database: database, backups: backups, recovery: recovery)
        } catch DaemonDatabaseError.newerSchema(let unknown) {
            logger.error("Database off (memory only): a newer daemon's migrations \(unknown, privacy: .public)")
            return DaemonDatabaseOpening(failure: .newerSchema(unknown))
        } catch {
            logger.error("Database off (memory only): \(error.localizedDescription, privacy: .public)")
            return DaemonDatabaseOpening(failure: .openFailed(error.localizedDescription))
        }
    }
}
