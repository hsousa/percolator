import Foundation
@testable import PercolatorStore
import Testing

/// Unsent notes (#1644, #1648): one row per tab, gone with its session.
@Suite(.timeLimit(.minutes(1))) struct TabNoteTablesTests {
    static func json(_ text: String) -> Data { Data(text.utf8) }

    static func open(_ dir: StoreTempDir) throws -> DaemonDatabase {
        try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
    }

    static func seed(_ database: DaemonDatabase) throws {
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: json("{}")))
            for id in ["h:s", "h:t"] { try tx.upsertSession(StoredSession(id: id, projectID: "h:p", json: json("{}"))) }
        }
    }

    @Test(arguments: NoteTable.allCases) func rowsUpsertInPlaceAndSurviveAReopen(table: NoteTable) throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        do {
            let database = try Self.open(dir)
            try Self.seed(database)
            for text in ["1", "2"] {
                try database.write { try $0.upsertNotes(in: table, tabID: "h:b", sessionID: "h:s", json: Self.json(text)) }
            }
            try database.write { try $0.upsertNotes(in: table, tabID: "h:c", sessionID: "h:t", json: Self.json("c")) }
            try database.write { try $0.deleteNotes(in: table, tabID: "h:c") }
        }
        let rows = try Self.open(dir).read { try $0.notes(in: table) }
        #expect(rows.map(\.tabID) == ["h:b"] && rows.map(\.sessionID) == ["h:s"] && rows.map(\.json) == [Self.json("2")])
    }

    @Test(arguments: NoteTable.allCases) func rowsGoWithTheirSessionAndNeedOne(table: NoteTable) throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try Self.seed(database)
        #expect(throws: (any Error).self) {
            try database.write { try $0.upsertNotes(in: table, tabID: "h:b", sessionID: "h:none", json: Self.json("x")) }
        }
        try database.write { tx in
            try tx.upsertNotes(in: table, tabID: "h:b", sessionID: "h:s", json: Self.json("x"))
            try tx.upsertNotes(in: table, tabID: "h:c", sessionID: "h:t", json: Self.json("y"))
        }
        try database.write { try $0.deleteSession(id: "h:s") }
        #expect(try database.read { try $0.notes(in: table).map(\.tabID) } == ["h:c"])
        try database.write { try $0.deleteProject(id: "h:p") }
        #expect(try database.read { try $0.notes(in: table).isEmpty })
    }

    @Test func theTablesAreApart() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try Self.seed(database)
        try database.write { try $0.upsertNotes(in: .simulator, tabID: "h:t", sessionID: "h:s", json: Self.json("x")) }
        #expect(try database.read { try $0.notes(in: .browser).isEmpty && $0.notes(in: .simulator).count == 1 })
    }
}
