import Foundation
@testable import PercolatorCore
import PercolatorProtocol
@_spi(Testing) import PercolatorStore

/// `StateStore`'s rows in a home's daemon database (#1001), for tests that seed state before a store loads it or read
/// what a store committed. Opens its own connection per call (closed on return): never while a store of the same home
/// writes.
enum StateRows {
    /// Commits the given rows (encoded as `StateStore` stores them) in one transaction; creates the database.
    static func seed(
        _ paths: PercolatorPaths, projects: [Project] = [], sessions: [Session] = [], sidebar: SidebarLayout? = nil
    ) throws {
        try withDatabase(paths) { database in
            let encoder = PercolatorJSON.encoder()
            encoder.userInfo[.persistsLegacyProjectSettings] = true
            encoder.userInfo[.persistsSpawnRequests] = true
            try database.write { tx in
                for project in projects {
                    try tx.upsertProject(StoredProject(id: project.id.description, json: try encoder.encode(project)))
                }
                for session in sessions {
                    try tx.upsertSession(StoredSession(
                        id: session.id.description, projectID: session.projectID.description, json: try encoder.encode(session)
                    ))
                }
                if let sidebar { try tx.setSidebar(try encoder.encode(sidebar)) }
            }
        }
    }

    /// Raw rows: a payload a hand edit or another build wrote (`json` as given).
    static func seedRaw(_ paths: PercolatorPaths, project: (id: String, json: String)? = nil,
                        session: (id: String, projectID: String, json: String)? = nil, sidebar: String? = nil) throws {
        try withDatabase(paths) { database in
            try database.write { tx in
                if let project { try tx.upsertProject(StoredProject(id: project.id, json: Data(project.json.utf8))) }
                if let session {
                    try tx.upsertSession(StoredSession(id: session.id, projectID: session.projectID, json: Data(session.json.utf8)))
                }
                if let sidebar { try tx.setSidebar(Data(sidebar.utf8)) }
            }
        }
    }

    /// Rewrites the project's stored payload as parsed JSON (never a text replace), as a hand edit or another build would.
    static func editProject(_ paths: PercolatorPaths, _ id: ProjectID, _ edit: (inout [String: Any]) throws -> Void) throws {
        try withDatabase(paths) { database in
            try database.write { tx in
                guard let row = try tx.projects().first(where: { $0.id == id.description }),
                      var object = try JSONSerialization.jsonObject(with: row.json) as? [String: Any] else { throw Missing() }
                try edit(&object)
                try tx.upsertProject(StoredProject(id: row.id, json: try JSONSerialization.data(withJSONObject: object)))
            }
        }
    }

    /// Rewrites the session's stored payload text.
    static func editSessionText(_ paths: PercolatorPaths, _ id: SessionID, _ edit: (String) -> String) throws {
        try withDatabase(paths) { database in
            try database.write { tx in
                guard var row = try tx.sessions().first(where: { $0.id == id.description }) else { throw Missing() }
                row.json = Data(edit(String(decoding: row.json, as: UTF8.self)).utf8)
                try tx.upsertSession(row)
            }
        }
    }

    /// Rewrites the session's stored payload as parsed JSON.
    static func editSession(_ paths: PercolatorPaths, _ id: SessionID, _ edit: (inout [String: Any]) throws -> Void) throws {
        try withDatabase(paths) { database in
            try database.write { tx in
                guard var row = try tx.sessions().first(where: { $0.id == id.description }),
                      var object = try JSONSerialization.jsonObject(with: row.json) as? [String: Any] else { throw Missing() }
                try edit(&object)
                row.json = try JSONSerialization.data(withJSONObject: object)
                try tx.upsertSession(row)
            }
        }
    }

    struct Missing: Error {}

    /// The stored payloads, decoded.
    static func read(_ paths: PercolatorPaths) throws -> (projects: [Project], sessions: [Session], sidebar: SidebarLayout?) {
        try withDatabase(paths) { database in
            let decoder = PercolatorJSON.decoder()
            return try database.read { tx in
                (
                    try tx.projects().map { try decoder.decode(Project.self, from: $0.json) },
                    try tx.sessions().map { try decoder.decode(Session.self, from: $0.json) },
                    try tx.sidebar().map { try decoder.decode(SidebarLayout.self, from: $0) }
                )
            }
        }
    }

    /// The stored session payload's text (what a field encodes to), nil when there is no row.
    static func sessionJSON(_ paths: PercolatorPaths, _ id: SessionID) throws -> String? {
        try withDatabase(paths) { database in
            try database.read { tx in
                try tx.sessions().first { $0.id == id.description }.map { String(decoding: $0.json, as: UTF8.self) }
            }
        }
    }

    static func sessions(_ paths: PercolatorPaths) throws -> [Session] {
        try withDatabase(paths) { database in
            let decoder = PercolatorJSON.decoder()
            return try database.read { tx in try tx.sessions().map { try decoder.decode(Session.self, from: $0.json) } }
        }
    }

    static func session(_ paths: PercolatorPaths, _ id: SessionID) throws -> Session? {
        try sessions(paths).first { $0.id == id }
    }

    static func projects(_ paths: PercolatorPaths) throws -> [Project] { try read(paths).projects }

    static func sidebar(_ paths: PercolatorPaths) throws -> SidebarLayout? { try read(paths).sidebar }

    /// Makes every write of `table` (`project`, `session`, `sidebar`) fail until `allowWrites` (a full disk, a lock).
    static func failWrites(_ paths: PercolatorPaths, of table: String) throws {
        try withDatabase(paths) { database in
            try database.execute(sql: """
                CREATE TRIGGER fail_\(table)_insert BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
                CREATE TRIGGER fail_\(table)_update BEFORE UPDATE ON \(table) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
                CREATE TRIGGER fail_\(table)_delete BEFORE DELETE ON \(table) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
                """)
        }
    }

    /// Makes inserts and updates of the session row `id` fail (the other rows still write).
    static func failWrites(_ paths: PercolatorPaths, ofSession id: SessionID) throws {
        try withDatabase(paths) { database in
            let condition = "WHEN NEW.id = '\(id.description.replacingOccurrences(of: "'", with: "''"))'"
            try database.execute(sql: """
                CREATE TRIGGER fail_session_insert BEFORE INSERT ON session \(condition) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
                CREATE TRIGGER fail_session_update BEFORE UPDATE ON session \(condition) BEGIN SELECT RAISE(ABORT, 'test: writes fail'); END;
                """)
        }
    }

    static func allowWrites(_ paths: PercolatorPaths, of table: String) throws {
        try withDatabase(paths) { database in
            try database.execute(sql: """
                DROP TRIGGER IF EXISTS fail_\(table)_insert; DROP TRIGGER IF EXISTS fail_\(table)_update;
                DROP TRIGGER IF EXISTS fail_\(table)_delete;
                """)
        }
    }

    private static func withDatabase<T>(_ paths: PercolatorPaths, _ body: (DaemonDatabase) throws -> T) throws -> T {
        try paths.createRoot()
        let database = try DaemonDatabase.open(at: paths.databaseFile)
        defer { try? database.close() }
        return try body(database)
    }
}
