import Foundation
import GRDB
@testable import PercolatorStore
import Testing

/// The conversation tables (ADR 0028): open records, positions and seqs, rewrites, blobs, fork copies, deletes.
@Suite(.timeLimit(.minutes(1))) struct ConversationStoreTests {
    static let owner = ConversationOwner(agentID: "h:a1", sessionID: "h:s1", projectID: "h:p1", provider: "claude")
    static let start = Date(timeIntervalSince1970: 1_000_000)

    struct Rig {
        let dir: StoreTempDir
        let url: URL
        var store: ConversationStore

        init() throws {
            dir = try StoreTempDir()
            url = dir.url.appending(path: "d.sqlite")
            store = ConversationStore(try DaemonDatabase.open(at: url))
        }

        mutating func reopen() throws {
            try store.database.pool.close()
            store = ConversationStore(try DaemonDatabase.open(at: url))
        }

        func blobCount() throws -> Int {
            try store.database.pool.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM blob") ?? -1 }
        }
    }

    static func item(_ position: Int, _ text: String, kind: String = "user", messageID: String? = nil) -> StoredItem {
        StoredItem(position: position, kind: kind, messageID: messageID, text: text, payload: Data(text.utf8))
    }

    static func blob(_ name: String) -> StoredBlob {
        StoredBlob(sha256: String(repeating: name, count: 64).prefix(64).description, mime: "image/jpeg", data: Data(name.utf8))
    }

    @Test func openReturnsTheAgentsOpenConversationUntilItEnds() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        let first = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        #expect(first.id == "c1" && first.endedAt == nil && first.parentID == nil)
        #expect(try rig.store.openConversation(for: Self.owner, newID: "c2", at: Self.start).id == "c1")

        try rig.store.endConversation("c1", at: Self.start.addingTimeInterval(5))
        #expect(try rig.store.openConversation(agentID: Self.owner.agentID) == nil)
        let second = try rig.store.openConversation(for: Self.owner, newID: "c2", at: Self.start.addingTimeInterval(6))
        #expect(second.id == "c2")
        let all = try rig.store.conversations(agentID: Self.owner.agentID)
        #expect(all.map(\.id) == ["c1", "c2"])
        #expect(all[0].endedAt == Self.start.addingTimeInterval(5))
    }

    @Test func providerIDIsUniquePerProvider() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        var other = Self.owner
        other.agentID = "h:a2"
        _ = try rig.store.openConversation(for: other, newID: "c2", at: Self.start)
        try rig.store.setProviderConversationID("claude-1", of: "c1")
        try rig.store.setProviderConversationID("claude-1", of: "c2")
        #expect(try rig.store.conversation("c1")?.providerConversationID == "claude-1")
        #expect(try rig.store.conversation("c2")?.providerConversationID == nil)
    }

    @Test func rewritesKeepPositionAndSeqAndSurviveReopen() throws {
        var rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.write([.item(Self.item(0, "hello")), .item(Self.item(1, "partial", kind: "assistant", messageID: "m1"))], to: "c1")
        try rig.store.write([
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, text: "out", payload: Data("r".utf8))),
            .item(Self.item(1, "complete", kind: "assistant", messageID: "m1")),
            .item(Self.item(2, "next")),
        ], to: "c1")
        try rig.reopen()

        let items = try rig.store.items(of: "c1")
        #expect(items.map(\.position) == [0, 1, 2])
        #expect(items.map(\.seq) == [0, 1, 3])
        #expect(items[1].text == "complete" && items[1].payload == Data("complete".utf8))
        #expect(try rig.store.toolResults(of: "c1").map(\.seq) == [2])
        #expect(try rig.store.nextPosition(of: "c1") == 3)
        #expect(try rig.store.nextPosition(of: "absent") == 0)
    }

    @Test func blobsAreSharedByHashAndDroppedWhenNothingReferencesThem() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let shot = Self.blob("a")
        let other = Self.blob("b")
        try rig.store.write([
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, payload: Data(), blobs: [shot, other])),
            .toolResult(StoredToolResult(toolUseID: "t2", isError: false, payload: Data(), blobs: [shot])),
        ], to: "c1")
        #expect(try rig.blobCount() == 2)
        #expect(try rig.store.blob(shot.sha256) == shot)
        #expect(Set(try rig.store.toolResults(of: "c1")[0].blobHashes) == [shot.sha256, other.sha256])

        // t1 rewritten without its pictures: `other` had no other reference, `shot` is still t2's.
        try rig.store.write([.toolResult(StoredToolResult(toolUseID: "t1", isError: true, payload: Data()))], to: "c1")
        #expect(try rig.blobCount() == 1)
        #expect(try rig.store.blob(other.sha256) == nil)
        #expect(try rig.store.toolResults(of: "c1").map(\.isError) == [true, false])
    }

    @Test func forkCopiesRowsThroughTheCutAndResultsBeforeIt() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let shot = Self.blob("a")
        try rig.store.write([
            .item(Self.item(0, "q1")),
            .item(Self.item(1, "a1", kind: "assistant", messageID: "m1")),
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, payload: Data(), blobs: [shot])),
            .item(Self.item(2, "done", kind: "turnResult")),
            .item(Self.item(3, "q2")),
            .toolResult(StoredToolResult(toolUseID: "t2", isError: false, payload: Data())),
            .item(Self.item(4, "done", kind: "turnResult")),
        ], to: "c1")
        let located = try #require(try rig.store.locate(messageID: "m1", agentID: Self.owner.agentID))
        #expect(located.conversationID == "c1" && located.position == 1)
        let cut = try #require(try rig.store.firstPosition(of: ["turnResult"], from: located.position, in: "c1"))
        #expect(cut == 2)

        var forkOwner = Self.owner
        forkOwner.agentID = "h:a2"
        forkOwner.sessionID = "h:s2"
        try rig.store.fork("c1", through: cut, into: ConversationRecord(id: "f1", owner: forkOwner, startedAt: Self.start))

        let fork = try #require(try rig.store.conversation("f1"))
        #expect(fork.parentID == "c1" && fork.cutPosition == 2 && fork.endedAt == nil)
        #expect(try rig.store.items(of: "f1").map(\.text) == ["q1", "a1", "done"])
        let results = try rig.store.toolResults(of: "f1")
        #expect(results.map(\.toolUseID) == ["t1"] && results[0].blobHashes == [shot.sha256])
        #expect(try rig.store.openConversation(agentID: "h:a2")?.id == "f1")
        #expect(try rig.store.nextPosition(of: "f1") == 3)

        // The source going leaves the fork whole, its picture kept, its parent link cleared.
        try rig.store.deleteConversation("c1")
        #expect(try rig.store.conversation("f1")?.parentID == nil)
        #expect(try rig.store.items(of: "f1").count == 3)
        #expect(try rig.store.blob(shot.sha256) != nil)
    }

    @Test func deletesByProjectAndSessionTakeRowsAndOrphanBlobs() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        var keptOwner = Self.owner
        keptOwner.agentID = "h:a9"
        keptOwner.sessionID = "h:s9"
        keptOwner.projectID = "h:p9"
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.endConversation("c1", at: Self.start)
        _ = try rig.store.openConversation(for: Self.owner, newID: "c2", at: Self.start)
        _ = try rig.store.openConversation(for: keptOwner, newID: "k1", at: Self.start)
        try rig.store.write([.item(Self.item(0, "x")), .toolResult(StoredToolResult(toolUseID: "t", isError: false, payload: Data(), blobs: [Self.blob("a")]))], to: "c1")
        try rig.store.write([.item(Self.item(0, "y"))], to: "k1")

        #expect(try rig.store.deleteConversations(sessionID: "h:s-other") == 0)
        #expect(try rig.store.deleteConversations(projectID: Self.owner.projectID) == 2)
        #expect(try rig.store.conversations(agentID: Self.owner.agentID).isEmpty)
        #expect(try rig.store.items(of: "c1").isEmpty)
        #expect(try rig.blobCount() == 0)
        #expect(try rig.store.items(of: "k1").count == 1)

        #expect(try rig.store.deleteConversations(sessionID: "h:s9") == 1)
        #expect(try rig.store.conversation("k1") == nil)
    }
}
