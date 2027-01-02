import Foundation
import GRDB
import Testing
@_spi(Testing) import PercolatorStore

/// Another program's database, read and never written (#1728).
@Suite(.timeLimit(.minutes(1))) struct ForeignDatabaseTests {
    private static let sql = "CREATE TABLE t (a TEXT, b INTEGER, c REAL, d BLOB); INSERT INTO t VALUES ('x', 7, 1.5, x'00'), (NULL, NULL, NULL, NULL)"

    @Test func readsEveryValueAsText() throws {
        let temp = try StoreTempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "state.sqlite")
        try ForeignDatabase.create(at: url, sql: Self.sql)
        #expect(try ForeignDatabase.rows(at: url, sql: "SELECT a, b, c, d FROM t ORDER BY b DESC") == [["x", "7", "1.5", nil], [nil, nil, nil, nil]])
    }

    /// Its owner has it open, with rows still in the log.
    @Test func readsWhatItsOwnerHasNotCheckpointed() throws {
        let temp = try StoreTempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "state.sqlite")
        try ForeignDatabase.create(at: url, sql: "CREATE TABLE t (a TEXT)")
        let owner = try DatabasePool(path: url.path)
        try owner.write { try $0.execute(sql: "INSERT INTO t VALUES ('new')") }
        #expect(try ForeignDatabase.rows(at: url, sql: "SELECT a FROM t") == [["new"]])
        try owner.write { try $0.execute(sql: "INSERT INTO t VALUES ('after')") }
        try owner.close()
    }

    @Test func refusesWhatIsNotThereAndChangesNothing() throws {
        let temp = try StoreTempDir()
        defer { temp.remove() }
        let missing = temp.url.appending(path: "missing.sqlite"), other = temp.url.appending(path: "other.sqlite")
        #expect(throws: (any Error).self) { try ForeignDatabase.rows(at: missing, sql: "SELECT 1") }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        try Data("not a database, whatever its name says".utf8).write(to: other)
        #expect(throws: (any Error).self) { try ForeignDatabase.rows(at: other, sql: "SELECT a FROM t") }
        let url = temp.url.appending(path: "state.sqlite")
        try ForeignDatabase.create(at: url, sql: Self.sql)
        let before = try Data(contentsOf: url)
        #expect(throws: (any Error).self) { try ForeignDatabase.rows(at: url, sql: "SELECT gone FROM t") }
        #expect(throws: (any Error).self) { try ForeignDatabase.rows(at: url, sql: "DELETE FROM t") }
        #expect(try Data(contentsOf: url) == before)
    }
}
