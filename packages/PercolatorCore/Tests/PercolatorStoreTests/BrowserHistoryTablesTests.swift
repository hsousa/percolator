import Foundation
@testable import PercolatorStore
import Testing

/// Browser tabs' Back/Forward (#1666): one row per tab, gone with its session.
@Suite(.timeLimit(.minutes(1))) struct BrowserHistoryTablesTests {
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

    @Test func rowsUpsertInPlaceAndSurviveAReopen() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        do {
            let database = try Self.open(dir)
            try Self.seed(database)
            for text in ["1", "2"] {
                try database.write { try $0.upsertBrowserHistory(tabID: "h:b", sessionID: "h:s", json: Self.json(text)) }
            }
            try database.write { try $0.upsertBrowserHistory(tabID: "h:c", sessionID: "h:t", json: Self.json("c")) }
            try database.write { try $0.deleteBrowserHistory(tabID: "h:c") }
        }
        let rows = try Self.open(dir).read { try $0.browserHistories() }
        #expect(rows.map(\.tabID) == ["h:b"] && rows.map(\.sessionID) == ["h:s"] && rows.map(\.json) == [Self.json("2")])
    }

    @Test func rowsGoWithTheirSessionAndNeedOne() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try Self.seed(database)
        #expect(throws: (any Error).self) {
            try database.write { try $0.upsertBrowserHistory(tabID: "h:b", sessionID: "h:none", json: Self.json("x")) }
        }
        try database.write { tx in
            try tx.upsertBrowserHistory(tabID: "h:b", sessionID: "h:s", json: Self.json("x"))
            try tx.upsertBrowserHistory(tabID: "h:c", sessionID: "h:t", json: Self.json("y"))
        }
        try database.write { try $0.deleteSession(id: "h:s") }
        #expect(try database.read { try $0.browserHistories().map(\.tabID) } == ["h:c"])
        try database.write { try $0.deleteProject(id: "h:p") }
        #expect(try database.read { try $0.browserHistories().isEmpty })
    }
}
