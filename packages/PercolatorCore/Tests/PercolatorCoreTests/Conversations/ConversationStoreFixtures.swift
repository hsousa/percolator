import Foundation
@_spi(Testing) import PercolatorStore

/// Database files in states the daemon must cope with, made without GRDB (Core tests never import it).
enum ConversationStoreFixtures {
    /// A database a newer daemon wrote: this build's migrations plus one it doesn't know.
    static func writeNewerSchema(at url: URL) throws {
        let database = try DaemonDatabase.open(at: url)
        try database.recordForeignMigration("999-from-the-future")
        try database.close()
    }

    static func isNewerSchema(at url: URL) -> Bool {
        do {
            try DaemonDatabase.open(at: url).close()
            return false
        } catch DaemonDatabaseError.newerSchema {
            return true
        } catch {
            return false
        }
    }
}
