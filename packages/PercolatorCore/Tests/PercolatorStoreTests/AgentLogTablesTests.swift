import Foundation
@testable import PercolatorStore
import Testing

/// The per-agent log tables (#1002) and the agent note (#758).
@Suite(.timeLimit(.minutes(1))) struct AgentLogTablesTests {
    struct Failure: Error {}

    private static func json(_ text: String) -> Data { Data(text.utf8) }

    private static func open(_ dir: StoreTempDir) throws -> DaemonDatabase {
        let database = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
        try database.write { tx in
            try tx.upsertProject(StoredProject(id: "h:p", json: json("p")))
            try tx.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: json("s")))
        }
        return database
    }

    @Test func rowsRoundTripUpsertInPlaceDeleteAndSurviveReopen() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        for value in ["1", "2"] {
            try database.write { tx in
                try tx.upsertPromptQueue(agentID: "h:a", sessionID: "h:s", json: Self.json("q" + value))
                try tx.upsertTaskLog(agentID: "h:a", sessionID: "h:s", json: Self.json("t" + value))
                try tx.upsertAgentNote(agentID: "h:a", sessionID: "h:s", json: Self.json("n" + value))
            }
        }
        try database.close()
        let reopened = try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite"))
        try reopened.read { (tx: DaemonTransaction) throws in
            #expect(try tx.promptQueue(agentID: "h:a") == Self.json("q2"))
            #expect(try tx.taskLog(agentID: "h:a") == Self.json("t2"))
            #expect(try tx.agentNote(agentID: "h:a") == Self.json("n2"))
        }
        try reopened.write { tx in
            try tx.deletePromptQueue(agentID: "h:a")
            try tx.deleteTaskLog(agentID: "h:a")
            try tx.deleteTaskLog(agentID: "h:a")
            try tx.deleteAgentNote(agentID: "h:a")
            try tx.deleteAgentNote(agentID: "h:a")
        }
        try reopened.read { (tx: DaemonTransaction) throws in
            #expect(try tx.promptQueue(agentID: "h:a") == nil)
            #expect(try tx.taskLog(agentID: "h:a") == nil)
            #expect(try tx.agentNote(agentID: "h:a") == nil)
        }
    }

    @Test func removingTheProjectCascadesToEveryAgentLog() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        try database.write { tx in
            try tx.upsertPromptQueue(agentID: "h:a", sessionID: "h:s", json: Self.json("q"))
            try tx.upsertTaskLog(agentID: "h:a", sessionID: "h:s", json: Self.json("t"))
            try tx.upsertAgentNote(agentID: "h:a", sessionID: "h:s", json: Self.json("n"))
        }
        // Rewriting the session keeps them.
        try database.write { try $0.upsertSession(StoredSession(id: "h:s", projectID: "h:p", json: Self.json("s2"))) }
        #expect(try database.read { try $0.promptQueue(agentID: "h:a") } != nil)
        #expect(try database.read { try $0.agentNote(agentID: "h:a") } != nil)
        try database.write { try $0.deleteProject(id: "h:p") }
        try database.read { (tx: DaemonTransaction) throws in
            #expect(try tx.promptQueue(agentID: "h:a") == nil)
            #expect(try tx.taskLog(agentID: "h:a") == nil)
            #expect(try tx.agentNote(agentID: "h:a") == nil)
        }
    }

    @Test func aRowNeedsAStoredSessionAndAFailedTransactionWritesNothing() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let database = try Self.open(dir)
        #expect(throws: (any Error).self) {
            try database.write { try $0.upsertPromptQueue(agentID: "h:a", sessionID: "h:gone", json: Self.json("q")) }
        }
        #expect(throws: (any Error).self) {
            try database.write { try $0.upsertAgentNote(agentID: "h:a", sessionID: "h:gone", json: Self.json("n")) }
        }
        #expect(throws: Failure.self) {
            try database.write { tx in
                try tx.upsertTaskLog(agentID: "h:a", sessionID: "h:s", json: Self.json("t"))
                throw Failure()
            }
        }
        #expect(try database.read { try $0.taskLog(agentID: "h:a") } == nil)
    }
}
