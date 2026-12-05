import Foundation
import GRDB
@testable import PercolatorStore
import Synchronization
import Testing

/// The conversation store's size (#1278): payloads stored compressed, tool output stored once, only short tool-input
/// values indexed, old tool output aged out; migration 6 brings an older file there.
@Suite(.timeLimit(.minutes(1))) struct ConversationCompactionTests {
    static let owner = ConversationOwner(agentID: "h:a1", sessionID: "h:s1", projectID: "h:p1", provider: "claude")
    static let start = Date(timeIntervalSince1970: 1_000_000)

    static func rawPayloads(_ table: String, in database: DaemonDatabase) throws -> [Data] {
        try database.pool.read { try Data.fetchAll($0, sql: "SELECT payload FROM \(table) ORDER BY id") }
    }

    @Test func payloadsAreStoredCompressedAndReadBackWhole() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let body = Data(String(repeating: "{\"line\":\"the same words again\"}\n", count: 200).utf8)
        try store.write([
            .item(StoredItem(position: 0, kind: "user", text: "hi", payload: body)),
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, payload: body)),
        ], to: "c1")

        for table in ["item", "toolResult"] {
            let raw = try Self.rawPayloads(table, in: store.database)
            #expect(raw.count == 1 && raw[0] != body && raw[0].count < body.count / 4, "\(table) payload stored as is")
        }
        #expect(try store.items(of: "c1").map(\.payload) == [body])
        #expect(try store.toolResults(of: "c1").map(\.payload) == [body])
        #expect(try store.items(of: "c1", beforeOrdinal: nil, maxBytes: 1 << 20, maxCount: nil).items.map(\.payload) == [body])
    }

    /// A row whose payload doesn't inflate reads back with an empty payload (the caller skips it), never an error.
    @Test func aPayloadThatDoesNotInflateReadsAsEmpty() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try store.write([
            .item(StoredItem(position: 0, kind: "user", payload: Data("a".utf8))),
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, payload: Data("r".utf8))),
        ], to: "c1")
        try store.database.pool.write { db in
            for table in ["item", "toolResult"] {
                try db.execute(sql: "UPDATE \(table) SET payload = ?", arguments: [Data([0xFF, 0xFE, 0x00, 0x13, 0x37])])
            }
        }
        #expect(try store.items(of: "c1").map(\.payload) == [Data()])
        #expect(try store.toolResults(of: "c1").map(\.payload) == [Data()])
    }

    /// Fork copies the stored bytes and the write time as they are.
    @Test func forkCopiesCompressedPayloadsAndResultTimes() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try store.write([
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, time: Self.start, payload: Data("out".utf8))),
            .item(StoredItem(position: 0, kind: "assistant", payload: Data("reply".utf8))),
        ], to: "c1")
        try store.endConversation("c1", at: Self.start)
        var other = Self.owner
        other.agentID = "h:a2"
        try store.fork("c1", through: 0, into: ConversationRecord(id: "c2", owner: other, startedAt: Self.start))

        #expect(try store.items(of: "c2").map(\.payload) == [Data("reply".utf8)])
        let copied = try store.toolResults(of: "c2")
        #expect(copied.map(\.payload) == [Data("out".utf8)] && copied.map(\.time) == [Self.start])
    }

    // MARK: Age-out

    @Test func ageOutReplacesOldResultsOnceAndDropsTheirPictures() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let old = StoredBlob(sha256: String(repeating: "a", count: 64), mime: "image/png", data: Data("old".utf8))
        let shared = StoredBlob(sha256: String(repeating: "b", count: 64), mime: "image/png", data: Data("shared".utf8))
        try store.write([
            .toolResult(StoredToolResult(
                toolUseID: "old", isError: true, time: Self.start, payload: Data("old output".utf8), blobs: [old, shared]
            )),
            .toolResult(StoredToolResult(
                toolUseID: "new", isError: false, time: Self.start.addingTimeInterval(100), payload: Data("new output".utf8),
                blobs: [shared]
            )),
            .toolResult(StoredToolResult(toolUseID: "untimed", isError: false, payload: Data("untimed".utf8))),
        ], to: "c1")

        let seen = Mutex<[Data]>([])
        let aged = try store.ageOutToolResults(writtenBefore: Self.start.addingTimeInterval(50)) { payload in
            seen.withLock { $0.append(payload) }
            return Data("gone".utf8)
        }
        #expect(aged == 1)
        #expect(seen.withLock { $0 } == [Data("old output".utf8)])
        let results = Dictionary(uniqueKeysWithValues: try store.toolResults(of: "c1").map { ($0.toolUseID, $0) })
        #expect(results["old"]?.payload == Data("gone".utf8) && results["old"]?.isError == true)
        #expect(results["old"]?.blobHashes == [] && results["old"]?.time == nil)
        #expect(results["new"]?.payload == Data("new output".utf8) && results["new"]?.blobHashes == [shared.sha256])
        #expect(results["untimed"]?.payload == Data("untimed".utf8))
        #expect(try store.blob(old.sha256) == nil)
        #expect(try store.blob(shared.sha256) != nil)

        // Aged once: a later pass leaves it alone.
        #expect(try store.ageOutToolResults(writtenBefore: Self.start.addingTimeInterval(50)) { _ in Data("again".utf8) } == 0)
        #expect(try store.toolResults(of: "c1", toolUseIDs: ["old"]).first?.payload == Data("gone".utf8))
    }

    /// `stop` (shutdown) ends the pass between chunks; the next pass finishes the rest.
    @Test func ageOutStopsBetweenChunks() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try store.write((0..<250).map {
            .toolResult(StoredToolResult(toolUseID: "t\($0)", isError: false, time: Self.start, payload: Data("x".utf8)))
        }, to: "c1")
        let cutoff = Self.start.addingTimeInterval(1)
        let chunks = Mutex(0)
        let first = try store.ageOutToolResults(writtenBefore: cutoff, stop: { chunks.withLock { $0 += 1; return $0 > 1 } }) { _ in Data("gone".utf8) }
        #expect(first == 200)
        #expect(try store.ageOutToolResults(writtenBefore: cutoff, stop: { true }) { _ in Data("gone".utf8) } == 0)
        #expect(try store.ageOutToolResults(writtenBefore: cutoff) { _ in Data("gone".utf8) } == 50)
    }

    /// A payload the caller can't rewrite (nil) stays as it is, and is offered again next pass.
    @Test func ageOutLeavesAResultTheCallerCannotRewrite() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try store.write([
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, time: Self.start, payload: Data("odd".utf8))),
        ], to: "c1")
        #expect(try store.ageOutToolResults(writtenBefore: Self.start.addingTimeInterval(1)) { _ in nil } == 0)
        let kept = try store.toolResults(of: "c1")
        #expect(kept.map(\.payload) == [Data("odd".utf8)] && kept.map(\.time) == [Self.start])
    }

    /// A result rewritten after it aged (a late update of an old call) is kept again from its new time.
    @Test func aRewriteAfterAgeOutStartsOver() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let store = ConversationStore(try DaemonDatabase.open(at: dir.url.appending(path: "d.sqlite")))
        _ = try store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try store.write([.toolResult(StoredToolResult(toolUseID: "t1", isError: false, time: Self.start, payload: Data("a".utf8)))], to: "c1")
        _ = try store.ageOutToolResults(writtenBefore: Self.start.addingTimeInterval(1)) { _ in Data("gone".utf8) }
        let later = Self.start.addingTimeInterval(10)
        try store.write([.toolResult(StoredToolResult(toolUseID: "t1", isError: false, time: later, payload: Data("b".utf8)))], to: "c1")
        let row = try store.toolResults(of: "c1").first
        #expect(row?.payload == Data("b".utf8) && row?.time == later)
    }

    // MARK: Vacuum at open

    static func freePages(at url: URL, megabytes: Int) throws {
        let pool = try DatabasePool(path: url.path)
        try pool.write { db in
            try db.execute(sql: "CREATE TABLE filler (body BLOB)")
            try db.execute(sql: "INSERT INTO filler VALUES (zeroblob(?))", arguments: [megabytes * 1_000_000])
            try db.execute(sql: "DROP TABLE filler")
        }
        try pool.close()
    }

    /// A file mostly free (a vacuum an exit cut short, big deletes) is vacuumed at the next open, with no migration due;
    /// one with a little free space is left alone.
    @Test func openVacuumsOnlyAMostlyFreeFile() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        try DaemonDatabase.open(at: url).close()
        try Self.freePages(at: url, megabytes: 2)
        let reopened = try DaemonDatabase.open(at: url)
        #expect(try reopened.pool.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } == 0)

        // A little free space: far under the share.
        try reopened.pool.write { db in
            try db.execute(sql: "CREATE TABLE keep (body BLOB)")
            try db.execute(sql: "INSERT INTO keep VALUES (zeroblob(4000000))")
            try db.execute(sql: "CREATE TABLE gone (body BLOB)")
            try db.execute(sql: "INSERT INTO gone VALUES (zeroblob(100000))")
            try db.execute(sql: "DROP TABLE gone")
        }
        try reopened.close()
        let again = try DaemonDatabase.open(at: url)
        #expect(try again.pool.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } ?? 0 > 0)
        try again.close()
    }

    // MARK: Migration 6

    /// A file from before #1278 (plain payloads, tool output twice, whole tool inputs indexed) is compacted at open: the
    /// rows read back the same, the index keeps only short tool-input values, results get their write time, and the
    /// file is vacuumed.
    @Test func migrationSixCompactsAnOlderFile() throws {
        let dir = try StoreTempDir()
        defer { dir.remove() }
        let url = dir.url.appending(path: "d.sqlite")
        let longBody = String(repeating: "zebrafish body line\n", count: 20)
        let assistant = """
            {"type":"assistant","value":{"blocks":[{"type":"text","value":"done"},{"type":"toolUse","value":{"id":"u1",\
            "input":{"content":"\(longBody.replacing("\n", with: "\\n"))","file_path":"/src/Walrus.swift"},"name":"Write"}}],\
            "id":"m1","sentAt":"2026-11-26T23:50:28.574Z"}}
            """
        let resultPayload = Data(#"{"result":{"content":"tool output","isError":false,"toolUseID":"u1"}}"#.utf8)
        do {
            let pool = try DatabasePool(path: url.path)
            try Schema.migrator.migrate(pool, upTo: "5-drop-browser-grants")
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO conversation (id, agentID, sessionID, projectID, provider, startedAt)
                    VALUES ('c1', 'h:a1', 'h:s1', 'h:p1', 'claude', 100);
                    """)
                try db.execute(sql: """
                    INSERT INTO item (conversationID, position, seq, kind, time, text, toolNames, toolInputs, payload)
                    VALUES ('c1', 0, 0, 'assistant', 200, 'done', 'Write', ?, ?)
                    """, arguments: [longBody + "\n/src/Walrus.swift", Data(assistant.utf8)])
                try db.execute(sql: """
                    INSERT INTO toolResult (conversationID, toolUseID, seq, isError, text, payload)
                    VALUES ('c1', 'u1', 1, 0, 'tool output', ?), ('c1', 'u0', -1, 0, 'early', ?)
                    """, arguments: [resultPayload, resultPayload])
                // Pages the vacuum gives back.
                try db.execute(sql: "CREATE TABLE filler (body BLOB)")
                try db.execute(sql: "INSERT INTO filler VALUES (zeroblob(1000000))")
                try db.execute(sql: "DROP TABLE filler")
            }
            try pool.close()
        }

        let database = try DaemonDatabase.open(at: url)
        let store = ConversationStore(database)
        #expect(try store.items(of: "c1").map(\.payload) == [Data(assistant.utf8)])
        #expect(try store.items(of: "c1").first?.toolInputs == "/src/Walrus.swift")
        let results = Dictionary(uniqueKeysWithValues: try store.toolResults(of: "c1").map { ($0.toolUseID, $0) })
        #expect(results["u1"]?.payload == resultPayload)
        // After the newest item below it; before any item, the conversation's start.
        #expect(results["u1"]?.time == Date(timeIntervalSince1970: 200))
        #expect(results["u0"]?.time == Date(timeIntervalSince1970: 100))

        let columns = try database.pool.read { try Row.fetchAll($0, sql: "PRAGMA table_info(toolResult)").map { $0["name"] as String } }
        #expect(!columns.contains("text"))
        #expect(try Self.rawPayloads("item", in: database).first != Data(assistant.utf8))

        func hits(_ term: String) throws -> Int {
            try store.search(terms: [term], scope: .everything, limit: 10, offset: 0, newestRowID: nil).hits.count
        }
        #expect(try hits("Walrus") == 1)
        #expect(try hits("zebrafish") == 0)
        #expect(try hits("done") == 1)

        let free = try database.pool.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") }
        #expect(free == 0)
    }
}
