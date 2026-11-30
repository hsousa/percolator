import Foundation
@_spi(Testing) import PercolatorStore

@testable import PercolatorCore

/// The daemon database under `directory` (`daemon.sqlite`, as `PercolatorPaths.databaseFile`). Each call opens it
/// anew, so a store built on a second call sees what a restarted daemon would. A failed open records no database.
func testDatabase(in directory: URL) throws -> DaemonDatabase {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return try DaemonDatabase.open(at: PercolatorPaths(root: directory).databaseFile)
}

/// Stores `json` as the row `id` of `table`, as a hand edit or an older build would have left it.
func seedRow(_ database: DaemonDatabase, _ table: EntityTable, owner: String = "", id: String, _ json: String) throws {
    try database.writeEntities { try $0.put(EntityRow(owner: owner, id: id, json: Data(json.utf8)), in: table) }
}

/// The json of every row of `table`, by id (one owner's, or all).
func storedRows(_ database: DaemonDatabase, _ table: EntityTable, owner: String? = nil) throws -> [String: String] {
    Dictionary(try database.entities(table, owner: owner).map { ($0.id, String(decoding: $0.json, as: UTF8.self)) }) { _, last in last }
}
