import Foundation
@testable import PercolatorStore
import Testing

/// `StateStore`'s tables (#1001): upserts in place, cascades, one transaction per `write`.
@Suite(.timeLimit(.minutes(1))) struct StateTablesTests {
    struct Failure: Error {}

    static func json(_ text: String) -> Data { Data(text.utf8) }

    static func open(_ dir: StoreTempDir) throws -> DaemonDatabase {
        try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
    }

    @Test func rowsRoundTripAndUpsertInPlace() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("p1")))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s1")))
            try tx.setSidebar(Self.json("b1"))
        }
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("p2")))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s2")))
            try tx.setSidebar(Self.json("b2"))
        }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.projects() == [StoredProject(id: "h:p", json: Self.json("p2"))])
            // Rewriting the project kept its session (an upsert, never a replace that cascades).
            #expect(try tx.sessions() == [StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s2"))])
            #expect(try tx.sidebar() == Self.json("b2"))
        }
    }

    @Test func emptyDatabaseHasNoRows() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.projects().isEmpty)
            #expect(try tx.sessions().isEmpty)
            #expect(try tx.sidebar() == nil)
        }
    }

    @Test func deletingAProjectDeletesItsSessionsOnly() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:a", json: Self.json("a")))
            try tx.upsertProject(StoredProject(id: "h:b", json: Self.json("b")))
            try tx.upsertSession(StoredSession(id: "h:s1", projectID: "h:a", json: Self.json("1")))
            try tx.upsertSession(StoredSession(id: "h:s2", projectID: "h:b", json: Self.json("2")))
        }
        try database.write { try $0.deleteProject(id: "h:a") }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.projects().map(\.id) == ["h:b"])
            #expect(try tx.sessions().map(\.id) == ["h:s2"])
        }
        try database.write { try $0.deleteSession(id: "h:s2") }
        #expect(try database.read { try $0.sessions() }.isEmpty)
    }

    @Test func aSessionOfAnUnknownProjectIsRefused() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        #expect(throws: (any Error).self) {
            try database.write { try $0.upsertSession(StoredSession(id: "h:s", projectID: "h:none", json: Self.json("s"))) }
        }
        #expect(try database.read { try $0.sessions() }.isEmpty)
    }

    /// A write that fails partway leaves none of its rows: related writes commit together or not at all.
    @Test func aThrowingWriteCommitsNothing() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { try $0.upsertProject(StoredProject(id: "h:p", json: Self.json("p"))) }
        #expect(throws: Failure.self) {
            try database.write { tx in
                try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s")))
                try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("changed")))
                throw Failure()
            }
        }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.sessions().isEmpty)
            #expect(try tx.projects() == [StoredProject(id: "h:p", json: Self.json("p"))])
        }
    }

    /// Typed rows and entity rows (`EntityTable`) share one transaction: both commit, or neither.
    @Test func entityRowsJoinTheSameTransaction() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        #expect(throws: Failure.self) {
            try database.write { tx in
                try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("p")))
                try tx.entities.put(EntityRow(id: "x", json: Self.json("e")), in: .hostCache)
                throw Failure()
            }
        }
        #expect(try database.read { try $0.projects() }.isEmpty)
        #expect(try database.entities(.hostCache).isEmpty)

        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("p")))
            try tx.entities.put(EntityRow(id: "x", json: Self.json("e")), in: .hostCache)
        }
        #expect(try database.read { try $0.projects() }.map(\.id) == ["h:p"])
        #expect(try database.entities(.hostCache) == [EntityRow(id: "x", json: Self.json("e"))])
    }

    @Test func rowsSurviveAReopen() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: Self.json("p")))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s")))
        }
        try database.close()
        let reopened = try Self.open(dir)
        #expect(try reopened.read { try $0.sessions() } == [StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s"))])
    }

    @Test func readsRefuseWrites() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        #expect(throws: (any Error).self) {
            try database.read { try $0.upsertProject(StoredProject(id: "h:p", json: Self.json("p"))) }
        }
    }
}
