import Foundation
@testable import PercolatorStore
import Testing

/// The merge queue's rows (#1590): upserts in place, gone with their project.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueTablesTests {
    static func json(_ text: String) -> Data { Data(text.utf8) }

    static func open(_ dir: StoreTempDir) throws -> DaemonDatabase {
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
        try database.write { tx in
            for id in ["h:a", "h:b"] { try tx.upsertProject(StoredProject(id: id, json: json("{}"))) }
        }
        return database
    }

    @Test func rowsRoundTripAndUpsertInPlace() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        for text in ["1", "2"] {
            try database.write { tx in
                try tx.upsertMergeQueue(projectID: "h:a", json: Self.json("q\(text)"))
                try tx.upsertMergeQueueEntry(id: "e", projectID: "h:a", json: Self.json("e\(text)"))
                try tx.upsertMergeQueueEntry(id: "f", projectID: "h:b", json: Self.json("f\(text)"))
            }
        }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.mergeQueue(projectID: "h:a") == Self.json("q2"))
            #expect(try tx.mergeQueue(projectID: "h:b") == nil)
            let entries = try tx.mergeQueueEntries(projectID: "h:a")
            #expect(entries.map(\.id) == ["e"])
            #expect(entries.map(\.json) == [Self.json("e2")])
        }
        try database.write { try $0.deleteMergeQueueEntry(id: "e") }
        #expect(try database.read { try $0.mergeQueueEntries(projectID: "h:a").isEmpty })
        #expect(try database.read { try $0.mergeQueueEntries(projectID: "h:b").map(\.id) } == ["f"])
    }

    @Test func rowsGoWithTheirProjectAndNeedOne() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { tx in
            try tx.upsertMergeQueue(projectID: "h:a", json: Self.json("q"))
            try tx.upsertMergeQueueEntry(id: "e", projectID: "h:a", json: Self.json("e"))
        }
        try database.write { try $0.deleteProject(id: "h:a") }
        #expect(try database.read { try $0.mergeQueue(projectID: "h:a") } == nil)
        #expect(try database.read { try $0.mergeQueueEntries(projectID: "h:a").isEmpty })
        #expect(throws: (any Error).self) { try database.write { try $0.upsertMergeQueue(projectID: "h:a", json: Self.json("q")) } }
    }
}
