import Foundation
@testable import PercolatorStore
import Testing

/// Reads that serve history (#869): the header, windows below a position cut by bytes, results by tool-use id.
@Suite(.timeLimit(.minutes(1))) struct ConversationStoreReadTests {
    typealias Rig = ConversationStoreTests.Rig
    static let owner = ConversationStoreTests.owner
    static let start = ConversationStoreTests.start

    static func item(_ position: Int, bytes: Int, kind: String = "user") -> StoredItem {
        StoredItem(position: position, kind: kind, payload: Data(repeating: UInt8(ascii: "x"), count: bytes))
    }

    @Test func infoIsStoredOnTheRecordAndSurvivesReopen() throws {
        var rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        #expect(try rig.store.conversation("c1")?.info == nil)
        try rig.store.setInfo(Data("{\"model\":\"a\"}".utf8), of: "c1")
        try rig.store.setInfo(Data("{\"model\":\"b\"}".utf8), of: "c1")
        try rig.reopen()
        #expect(try rig.store.conversation("c1")?.info == Data("{\"model\":\"b\"}".utf8))
        #expect(try rig.store.openConversation(agentID: Self.owner.agentID)?.info == Data("{\"model\":\"b\"}".utf8))
    }

    @Test func aForkKeepsItsSourcesInfo() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.write([.item(Self.item(0, bytes: 1))], to: "c1")
        try rig.store.setInfo(Data("i".utf8), of: "c1")
        var other = Self.owner
        other.agentID = "h:a2"
        try rig.store.fork("c1", through: 0, into: ConversationRecord(id: "f1", owner: other, startedAt: Self.start))
        #expect(try rig.store.conversation("f1")?.info == Data("i".utf8))
    }

    @Test func windowBelowAnOrdinalStopsAtTheByteBudgetButKeepsOneRow() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.write((0..<10).map { .item(Self.item($0, bytes: 100)) }, to: "c1")

        let newest = try rig.store.items(of: "c1", beforeOrdinal: nil, maxBytes: 350, maxCount: nil)
        #expect(newest.items.map(\.position) == [7, 8, 9] && newest.firstOrdinal == 7)
        let page = try rig.store.items(of: "c1", beforeOrdinal: 7, maxBytes: 250, maxCount: nil)
        #expect(page.items.map(\.position) == [5, 6] && page.firstOrdinal == 5)
        let counted = try rig.store.items(of: "c1", beforeOrdinal: 7, maxBytes: 10_000, maxCount: 4)
        #expect(counted.items.map(\.position) == [3, 4, 5, 6])
        // One row bigger than the budget still comes back alone, so paging always moves.
        let big = try rig.store.items(of: "c1", beforeOrdinal: 3, maxBytes: 10, maxCount: nil)
        #expect(big.items.map(\.position) == [2])
        let start = try rig.store.items(of: "c1", beforeOrdinal: 0, maxBytes: 10, maxCount: nil)
        #expect(start.items.isEmpty && start.firstOrdinal == 0)
        // Past the end reads from the last row; an unknown conversation is empty.
        #expect(try rig.store.items(of: "c1", beforeOrdinal: 50, maxBytes: 100, maxCount: nil).firstOrdinal == 9)
        let none = try rig.store.items(of: "nope", beforeOrdinal: nil, maxBytes: 100, maxCount: nil)
        #expect(none.items.isEmpty && none.firstOrdinal == 0)
    }

    /// Positions with a gap (a write that never landed): ordinals still count the rows there are, 0 up without holes.
    @Test func ordinalsCountRowsAcrossAGapInThePositions() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.write([0, 1, 4, 5, 6].map { .item(Self.item($0, bytes: 10)) }, to: "c1")

        let newest = try rig.store.items(of: "c1", beforeOrdinal: nil, maxBytes: 1_000, maxCount: 2)
        #expect(newest.items.map(\.position) == [5, 6] && newest.firstOrdinal == 3)
        let below = try rig.store.items(of: "c1", beforeOrdinal: 3, maxBytes: 1_000, maxCount: 2)
        #expect(below.items.map(\.position) == [1, 4] && below.firstOrdinal == 1)
        let first = try rig.store.items(of: "c1", beforeOrdinal: 1, maxBytes: 1_000, maxCount: 2)
        #expect(first.items.map(\.position) == [0] && first.firstOrdinal == 0)
    }

    @Test func aKindScanBelowAnOrdinalComesInChunks() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let kinds = ["user", "assistant", "assistant", "turnResult", "assistant", "assistant"]
        // Positions 0, 2, 4…: a scan cut by ordinal, not position.
        try rig.store.write(kinds.enumerated().map { .item(Self.item($0.offset * 2, bytes: 1, kind: $0.element)) }, to: "c1")

        let chunk = try rig.store.items(of: "c1", kind: "assistant", beforeOrdinal: 5, after: nil, limit: 2)
        #expect(chunk.map(\.position) == [2, 4])
        let next = try rig.store.items(of: "c1", kind: "assistant", beforeOrdinal: 5, after: 4, limit: 2)
        #expect(next.map(\.position) == [8], "ordinal 5 (position 10) is not below the cut")
        #expect(try rig.store.items(of: "c1", kind: "assistant", beforeOrdinal: 5, after: 8, limit: 2).isEmpty)
        #expect(try rig.store.items(of: "c1", kind: "assistant", beforeOrdinal: 99, after: nil, limit: 9).count == 4)
    }

    @Test func toolResultsByToolUseIDCarryTheirBlobHashes() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        let blob = ConversationStoreTests.blob("a")
        try rig.store.write([
            .toolResult(StoredToolResult(toolUseID: "t1", isError: false, payload: Data("1".utf8), blobs: [blob])),
            .toolResult(StoredToolResult(toolUseID: "t2", isError: true, payload: Data("2".utf8))),
            .toolResult(StoredToolResult(toolUseID: "t3", isError: false, payload: Data("3".utf8))),
        ], to: "c1")
        let found = try rig.store.toolResults(of: "c1", toolUseIDs: ["t3", "t1", "missing"])
        #expect(found.map(\.toolUseID) == ["t1", "t3"])
        #expect(found[0].blobHashes == [blob.sha256])
        #expect(try rig.store.toolResults(of: "c1", toolUseIDs: []).isEmpty)
    }

    @Test func lastItemOfAKindIsTheNewestByPosition() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.write([
            .item(Self.item(0, bytes: 1, kind: "turnResult")), .item(Self.item(1, bytes: 2, kind: "user")),
            .item(Self.item(2, bytes: 3, kind: "turnResult")), .item(Self.item(3, bytes: 4, kind: "user")),
        ], to: "c1")
        #expect(try rig.store.lastItem(of: "c1", kind: "turnResult")?.position == 2)
        #expect(try rig.store.lastItem(of: "c1", kind: "notice") == nil)
    }

    @Test func aWindowFromAnOrdinalCountsRowsNotPositions() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        // A gap at position 3 (a lost write): ordinals still run 0..<9.
        try rig.store.write([0, 1, 2, 4, 5, 6, 7, 8, 9].map { .item(Self.item($0, bytes: 1)) }, to: "c1")
        #expect(try rig.store.itemCount(of: "c1") == 9)
        #expect(try rig.store.items(of: "c1", fromOrdinal: 2, count: 3).map(\.position) == [2, 4, 5])
        #expect(try rig.store.items(of: "c1", fromOrdinal: 7, count: 5).map(\.position) == [8, 9])
        #expect(try rig.store.items(of: "c1", fromOrdinal: 9, count: 5).isEmpty)
        #expect(try rig.store.itemCount(of: "nope") == 0)
    }

    @Test func aSessionsLatestConversationIsItsNewestStartedOne() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        #expect(try rig.store.latestConversation(sessionID: Self.owner.sessionID) == nil)
        _ = try rig.store.openConversation(for: Self.owner, newID: "c1", at: Self.start)
        try rig.store.endConversation("c1", at: Self.start.addingTimeInterval(5))
        var other = Self.owner
        other.agentID = "h:a2"
        _ = try rig.store.openConversation(for: other, newID: "c2", at: Self.start.addingTimeInterval(10))
        _ = try rig.store.openConversation(for: Self.owner, newID: "c3", at: Self.start.addingTimeInterval(1))
        #expect(try rig.store.latestConversation(sessionID: Self.owner.sessionID)?.id == "c2")
        #expect(try rig.store.latestConversation(sessionID: "h:none") == nil)
    }
}
