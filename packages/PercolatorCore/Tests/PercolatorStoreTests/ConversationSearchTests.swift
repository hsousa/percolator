import Foundation
import GRDB
@testable import PercolatorStore
import Testing

/// The search index over item rows (#870): matching, ranking, scopes, pages, upkeep.
@Suite(.timeLimit(.minutes(1))) struct ConversationSearchTests {
    typealias Rig = ConversationStoreTests.Rig

    static let start = ConversationStoreTests.start

    static func owner(_ agent: String, session: String = "h:s1", project: String = "h:p1") -> ConversationOwner {
        ConversationOwner(agentID: agent, sessionID: session, projectID: project, provider: "claude")
    }

    static func row(
        _ position: Int, _ text: String?, kind: String = "user", tools: String? = nil, inputs: String? = nil,
        at seconds: Double = 0
    ) -> ConversationWrite {
        .item(StoredItem(
            position: position, kind: kind, time: start.addingTimeInterval(seconds), text: text, toolNames: tools,
            toolInputs: inputs, payload: Data((text ?? "").utf8)
        ))
    }

    static func conversation(_ rig: Rig, _ id: String, _ owner: ConversationOwner, _ writes: [ConversationWrite]) throws {
        _ = try rig.store.openConversation(for: owner, newID: id, at: start)
        try rig.store.write(writes, to: id)
    }

    static func find(
        _ rig: Rig, _ terms: [String], in scope: StoredSearchScope = .everything, limit: Int = 50, offset: Int = 0,
        newest: Int64? = nil
    ) throws -> StoredSearchPage {
        try rig.store.search(terms: terms, scope: scope, limit: limit, offset: offset, newestRowID: newest)
    }

    static func texts(_ page: StoredSearchPage) -> [String] {
        page.hits.map { $0.columns.text ?? $0.columns.toolInputs ?? "" }
    }

    @Test func matchesSubstringsInEveryIndexedColumnIgnoringCaseAndDiacritics() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [
            Self.row(0, "Rename the ConversationLog actor"),
            Self.row(1, nil, kind: "assistant", tools: "Bash", inputs: "swift test --filter Log"),
            Self.row(2, "Uma reunião amanhã", kind: "assistant"),
        ])
        #expect(try Set(Self.find(rig, ["log"]).hits.map(\.ordinal)) == [0, 1])
        #expect(try Self.find(rig, ["bash"]).hits.map(\.ordinal) == [1])
        #expect(try Self.find(rig, ["REUNIAO"]).hits.map(\.ordinal) == [2])
        #expect(try Self.find(rig, ["rename", "actor"]).hits.map(\.ordinal) == [0])
        #expect(try Self.find(rig, ["rename", "swift"]).hits.isEmpty)
    }

    @Test func onlyUserAndAssistantRowsAreIndexed() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [
            Self.row(0, "needle notice", kind: "notice"), Self.row(1, "needle result", kind: "turnResult"),
            Self.row(2, "needle exit", kind: "processExit"), Self.row(3, "needle prompt"),
        ])
        try rig.store.write([.toolResult(StoredToolResult(toolUseID: "t1", isError: false, text: "needle output", payload: Data()))], to: "c1")
        #expect(try Self.texts(Self.find(rig, ["needle"])) == ["needle prompt"])
    }

    @Test(arguments: ["\"", "a\"b\"c", "NEAR(", "foo*", "-bar", "text:abc", "(x) OR (y)", "100%_"])
    func querySyntaxIsLiteralText(_ term: String) throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "before \(term) after"), Self.row(1, "unrelated words")])
        let expected = term.unicodeScalars.count < ConversationStore.minimumTermLength ? [] : [0]
        #expect(try Self.find(rig, [term]).hits.map(\.ordinal) == expected)
    }

    @Test func shortTermsOnlyNarrowLongOnes() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "Open the PR today"), Self.row(1, "Open the issue")])
        #expect(try Self.find(rig, ["open", "pr"]).hits.map(\.ordinal) == [0])
        #expect(try Self.find(rig, ["pr"]).hits.isEmpty)
        #expect(try Self.find(rig, []).hits.isEmpty)
    }

    @Test func ranksByRelevanceThenRecency() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        let filler = String(repeating: "padding words here ", count: 40)
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [
            Self.row(0, "zebra \(filler)", at: 30), Self.row(1, "zebra zebra zebra", at: 10),
            Self.row(2, "zebra twin", at: 20), Self.row(3, "zebra twin", at: 25),
            Self.row(4, nil, kind: "assistant", inputs: "zebra zebra zebra", at: 40),
        ])
        let order = try Self.find(rig, ["zebra"]).hits.map(\.ordinal)
        #expect(order.first == 1)
        #expect(order.firstIndex(of: 3).flatMap { newer in order.firstIndex(of: 2).map { newer < $0 } } == true)
        // Text outweighs tool inputs.
        #expect(order.firstIndex(of: 1).flatMap { text in order.firstIndex(of: 4).map { text < $0 } } == true)
    }

    @Test func scopesNarrowToProjectSessionOrAgent() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "match one")])
        try Self.conversation(rig, "c2", Self.owner("h:a2", session: "h:s1"), [Self.row(0, "match two")])
        try Self.conversation(rig, "c3", Self.owner("h:a3", session: "h:s2"), [Self.row(0, "match three")])
        try Self.conversation(rig, "c4", Self.owner("h:a4", session: "h:s3", project: "h:p2"), [Self.row(0, "match four")])
        func found(_ scope: StoredSearchScope) throws -> Set<String> {
            try Set(Self.find(rig, ["match"], in: scope).hits.map(\.conversationID))
        }
        #expect(try found(.everything) == ["c1", "c2", "c3", "c4"])
        #expect(try found(.project("h:p1")) == ["c1", "c2", "c3"])
        #expect(try found(.session("h:s1")) == ["c1", "c2"])
        #expect(try found(.agent("h:a2")) == ["c2"])
        #expect(try found(.agent("h:none")) == [])
    }

    @Test func hitsNameTheirConversationAndOrdinalAcrossGaps() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "old"), Self.row(5, "old needle", at: 3)])
        try rig.store.endConversation("c1", at: Self.start)
        try Self.conversation(rig, "c2", Self.owner("h:a1"), [Self.row(0, "new needle", at: 9)])
        let hits = try Self.find(rig, ["needle"]).hits.sorted { $0.conversationID < $1.conversationID }
        #expect(hits.map(\.ordinal) == [1, 0])
        #expect(hits.map(\.isOpen) == [false, true])
        #expect(hits.map(\.sessionID) == ["h:s1", "h:s1"])
        #expect(hits.map(\.agentID) == ["h:a1", "h:a1"])
        #expect(hits.map(\.kind) == ["user", "user"])
        #expect(hits.map(\.time) == [Self.start.addingTimeInterval(3), Self.start.addingTimeInterval(9)])
    }

    @Test func rewriteReplacesWhatWasIndexed() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "partial draft", kind: "assistant")])
        try rig.store.write([Self.row(0, "final answer", kind: "assistant")], to: "c1")
        #expect(try Self.find(rig, ["draft"]).hits.isEmpty)
        #expect(try Self.find(rig, ["answer"]).hits.count == 1)
        try rig.store.write([Self.row(0, "final answer", kind: "notice")], to: "c1")
        #expect(try Self.find(rig, ["answer"]).hits.isEmpty)
    }

    @Test func forgettingRemovesHitsAndForkCopiesGainThem() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "keep needle")])
        try rig.store.fork("c1", through: 0, into: ConversationRecord(
            id: "c2", owner: Self.owner("h:a2", session: "h:s2", project: "h:p2"), startedAt: Self.start
        ))
        #expect(try Set(Self.find(rig, ["needle"]).hits.map(\.conversationID)) == ["c1", "c2"])
        try rig.store.deleteConversations(projectID: "h:p1")
        #expect(try Self.find(rig, ["needle"]).hits.map(\.conversationID) == ["c2"])
        try rig.store.deleteConversations(sessionID: "h:s2")
        #expect(try Self.find(rig, ["needle"]).hits.isEmpty)
        // Not merely hidden by the join: the index rows are gone, so a reused row id can't inherit them.
        #expect(try rig.store.database.pool.read {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM search WHERE search MATCH 'needle'")
        } == 0)
    }

    @Test func pagesDoNotRepeatOrShiftWhileRowsAreWritten() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), (0..<5).map { Self.row($0, "needle", at: Double($0)) })
        let first = try Self.find(rig, ["needle"], limit: 2)
        #expect(first.hits.map(\.ordinal) == [4, 3])
        #expect(first.hasMore)
        try rig.store.write([Self.row(5, "needle", at: 99)], to: "c1")
        let second = try Self.find(rig, ["needle"], limit: 2, offset: 2, newest: first.newestRowID)
        #expect(second.hits.map(\.ordinal) == [2, 1])
        let last = try Self.find(rig, ["needle"], limit: 2, offset: 4, newest: first.newestRowID)
        #expect(last.hits.map(\.ordinal) == [0])
        #expect(!last.hasMore)
    }

    @Test func rebuildFromPayloadsGivesTheSameHits() throws {
        let rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [
            Self.row(0, "first needle", at: 1), Self.row(1, "second needle", kind: "assistant", at: 2),
        ])
        let before = try Self.find(rig, ["needle"])
        #expect(before.hits.count == 2)
        try rig.store.database.pool.write { try $0.execute(sql: "INSERT INTO search (search) VALUES ('delete-all')") }
        #expect(try Self.find(rig, ["needle"]).hits.isEmpty)
        try rig.store.rebuildSearchIndex { _, payload in StoredSearchColumns(text: String(decoding: payload, as: UTF8.self)) }
        #expect(try Self.find(rig, ["needle"]) == before)
    }

    @Test func indexSurvivesVacuumAndReopen() throws {
        var rig = try Rig()
        defer { rig.dir.remove() }
        try Self.conversation(rig, "c1", Self.owner("h:a1"), [Self.row(0, "gone")])
        try Self.conversation(rig, "c2", Self.owner("h:a2", session: "h:s2"), [Self.row(0, "kept needle")])
        try rig.store.deleteConversation("c1")
        try rig.store.database.pool.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try rig.reopen()
        #expect(try Self.find(rig, ["needle"]).hits.map(\.conversationID) == ["c2"])
    }
}
