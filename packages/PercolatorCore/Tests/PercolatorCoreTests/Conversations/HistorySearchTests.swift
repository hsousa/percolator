import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// `history.search` over what the live write path stored (#870).
@Suite(.timeLimit(.minutes(1))) struct HistorySearchTests {
    static let agent = ConversationLogTests.agent
    static let other = ConversationLogTests.other

    static func reply(_ id: String, _ blocks: [ContentBlock], parent: String? = nil) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: parent, startIndex: 0, blocks: blocks))
    }

    static func call(_ name: String, _ input: JSONValue) -> ContentBlock {
        .toolUse(ToolUse(id: UUID().uuidString, name: name, input: input))
    }

    static func said(_ text: String, parent: String? = nil) -> AgentEvent {
        .userMessage(UserMessage(id: UUID().uuidString, text: text, parentToolUseID: parent, sentAt: ConversationLogTests.stamp))
    }

    static func rig(_ events: [AgentEvent]) async throws -> ConversationLogRig {
        let rig = try await ConversationLogRig(providerID: nil)
        rig.publish(events, for: agent)
        rig.log.recorder.finish(agent)
        return rig
    }

    static func marked(_ hit: HistorySearchHit) -> [String] {
        hit.matches.compactMap { match in
            let units = Array(hit.snippet.utf16)
            guard match.start >= 0, match.start + match.length <= units.count else { return nil }
            return String(decoding: units[match.start..<match.start + match.length], as: UTF16.self)
        }
    }

    @Test func hitsCarryTheirRowRoleAndSnippet() async throws {
        let rig = try await Self.rig([
            Self.said("where is the needle"),
            Self.reply("m1", [.text("The needle is here")]),
            Self.reply("m2", [Self.call("Bash", .object(["command": .string("grep -r needle .\nwc -l"), "timeout": .number(5)]))]),
            ConversationLogTests.turnEnd(),
        ])
        defer { rig.temp.remove() }
        let hits = try await rig.log.search(HistorySearchParams(query: "needle")).hits.sorted { $0.position < $1.position }
        #expect(hits.map(\.position) == [0, 1, 2])
        #expect(hits.map(\.role) == [.user, .assistant, .tool])
        #expect(hits.map(\.agentID) == [Self.agent, Self.agent, Self.agent])
        #expect(hits.map(\.sessionID) == Array(repeating: ConversationLogRig.session, count: 3))
        #expect(hits.map(\.current) == [true, true, true])
        #expect(hits.map(\.snippet) == ["where is the needle", "The needle is here", "Bash grep -r needle . wc -l"])
        #expect(hits.map(Self.marked) == [["needle"], ["needle"], ["needle"]])
        #expect(hits.first?.time != nil)
        #expect(Set(hits.map(\.conversationID)).count == 1)
    }

    @Test func outputSubagentsNoticesAndResultsAreNotSearched() async throws {
        let rig = try await Self.rig([
            Self.said("start"),
            Self.reply("m1", [Self.call("Task", .object(["prompt": .string("delegate")]))]),
            Self.said("needle from a subagent prompt", parent: "t1"),
            Self.reply("m2", [.text("needle from a subagent"), Self.call("Grep", .object(["pattern": .string("needle")]))], parent: "t1"),
            .toolResult(ToolResult(toolUseID: "t1", content: "needle output", isError: false, truncated: false)),
            .notice(AgentNotice(level: .info, text: "needle notice", sentAt: ConversationLogTests.stamp)),
            .turnCompleted(TurnResult(isError: false, subtype: "success", text: "needle result", durationMs: 1, costUSD: nil)),
            ConversationLogTests.exit(),
        ])
        defer { rig.temp.remove() }
        #expect(try await rig.log.search(HistorySearchParams(query: "needle")).hits.isEmpty)
        #expect(try await rig.log.search(HistorySearchParams(query: "delegate")).hits.map(\.position) == [1])
    }

    @Test func snippetsAreCutAroundTheFirstMatchWithUTF16Ranges() async throws {
        let before = String(repeating: "é👩‍👩‍👧 ", count: 40)
        let after = String(repeating: " tail", count: 60)
        let rig = try await Self.rig([Self.said(before + "Reunião\r\nREUNIAO" + after), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let hit = try #require(try await rig.log.search(HistorySearchParams(query: "reuniao")).hits.first)
        #expect(hit.snippet.hasPrefix("…"))
        #expect(hit.snippet.hasSuffix("…"))
        #expect(hit.snippet.count <= HistorySnippet.length + 2)
        #expect(hit.snippet.allSatisfy { !$0.isNewline })
        #expect(Self.marked(hit) == ["Reunião", "REUNIAO"])
    }

    @Test func aSnippetShowsWhatTheIndexFoundNotAnEarlierShortWord() async throws {
        let rig = try await Self.rig([Self.said("in " + String(repeating: "filler ", count: 60) + "zebra"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let hit = try #require(try await rig.log.search(HistorySearchParams(query: "in zebra")).hits.first)
        #expect(Self.marked(hit).contains("zebra"))
    }

    @Test func decomposedAccentsInAQueryStillMatch() async throws {
        let rig = try await Self.rig([Self.said("n\u{e9} abc"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let hits = try await rig.log.search(HistorySearchParams(query: "abc ne\u{301}")).hits
        #expect(hits.count == 1)
    }

    @Test func overlappingTermsMergeIntoOneRange() async throws {
        let rig = try await Self.rig([Self.said("a haystack"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let hit = try #require(try await rig.log.search(HistorySearchParams(query: "  hays \t ystack  ")).hits.first)
        #expect(Self.marked(hit) == ["haystack"])
    }

    @Test func positionsAreTheOnesHistoryPagesCountByAndClearedConversationsSaySo() async throws {
        let rig = try await ConversationLogRig(providerID: nil)
        defer { rig.temp.remove() }
        rig.publish([Self.said("old needle"), ConversationLogTests.turnEnd()], for: Self.agent)
        rig.publish([.conversationCleared, Self.said("one"), Self.said("new needle"), ConversationLogTests.turnEnd()], for: Self.agent)
        rig.log.recorder.finish(Self.agent)
        let hits = try await rig.log.search(HistorySearchParams(query: "needle")).hits.sorted { !$0.current && $1.current }
        #expect(hits.map(\.current) == [false, true])
        #expect(hits.map(\.position) == [0, 1])
        let current = try #require(hits.last)
        let page = try #require(await rig.log.page(current.conversationID, before: current.position + 1, maxCount: 1, maxBytes: 1 << 20))
        #expect(ConversationLogTests.texts(page.conversation) == ["new needle"])
    }

    @Test func scopesAndPagesFollowTheRequest() async throws {
        let rig = try await ConversationLogRig(providerID: nil)
        defer { rig.temp.remove() }
        rig.publish((0..<3).map { Self.said("needle \($0)") } + [ConversationLogTests.turnEnd()], for: Self.agent)
        rig.publish([Self.said("needle other"), ConversationLogTests.turnEnd()], for: Self.other)

        func count(_ params: HistorySearchParams) async throws -> Int { try await rig.log.search(params).hits.count }
        #expect(try await count(HistorySearchParams(query: "needle")) == 4)
        #expect(try await count(HistorySearchParams(query: "needle", agentID: Self.other)) == 1)
        #expect(try await count(HistorySearchParams(query: "needle", sessionID: ConversationLogRig.session)) == 4)
        #expect(try await count(HistorySearchParams(query: "needle", projectID: ProjectID(host: ConversationLogRig.host, local: "no"))) == 0)
        #expect(try await count(HistorySearchParams(query: "needle", limit: 0)) == 1)

        var found: [String] = []
        var cursor: String?
        repeat {
            let page = try await rig.log.search(HistorySearchParams(query: "needle", limit: 3, cursor: cursor))
            found += page.hits.map(\.snippet)
            cursor = page.nextCursor
        } while cursor != nil && found.count < 10
        #expect(found.sorted() == ["needle 0", "needle 1", "needle 2", "needle other"])
    }

    @Test(arguments: [
        HistorySearchParams(query: String(repeating: "a", count: HistorySearchParams.maxQueryLength + 1)),
        HistorySearchParams(query: "abc", cursor: "nope"),
        HistorySearchParams(query: "abc", cursor: "-1.5"),
        HistorySearchParams(query: "abc", cursor: "1.2.3"),
        HistorySearchParams(query: "abc", sessionID: ConversationLogRig.session, agentID: ConversationLogTests.agent),
    ])
    func badRequestsAreRefused(_ params: HistorySearchParams) async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) { try await rig.log.search(params) }
        #expect(error?.code == .invalidRequest)
    }

    @Test(arguments: ["", "   ", "ab", "\u{0}\u{0}\u{0}"]) func aQueryWithNothingToFindAnswersEmpty(_ query: String) async throws {
        let rig = try await Self.rig([Self.said("abc ab"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        #expect(try await rig.log.search(HistorySearchParams(query: query)) == HistorySearchResults(hits: []))
    }

    @Test func withoutADatabaseTheRequestFails() async throws {
        let error = await #expect(throws: ProtocolError.self) {
            try await ConversationLog.disabled().search(HistorySearchParams(query: "needle"))
        }
        #expect(error?.code == .invalidRequest)
    }

    @Test func forgettingAProjectRemovesItsHits() async throws {
        let rig = try await Self.rig([Self.said("needle"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        #expect(try await rig.log.search(HistorySearchParams(query: "needle")).hits.count == 1)
        await rig.log.deleteConversations(projectID: ConversationLogRig.project)
        #expect(try await rig.log.search(HistorySearchParams(query: "needle")).hits.isEmpty)
    }

    @Test func rebuildingTheIndexFromPayloadsGivesTheSameHits() async throws {
        let rig = try await Self.rig([
            Self.said("needle prompt"), Self.reply("m1", [.text("needle reply")]),
            Self.reply("m2", [Self.call("Read", .object(["path": .array([.string("/needle.swift")])]))]),
            Self.reply("m3", [.text("needle subagent")], parent: "t"), ConversationLogTests.turnEnd(),
        ])
        defer { rig.temp.remove() }
        let before = try await rig.log.search(HistorySearchParams(query: "needle"))
        #expect(before.hits.count == 3)
        try await rig.log.rebuildSearchIndex()
        #expect(try await rig.log.search(HistorySearchParams(query: "needle")) == before)
        // Rows the index never reads keep the text the write path gave them.
        let database = try #require(rig.log.database)
        let result = try ConversationStore(database).lastItem(of: try #require(before.hits.first).conversationID, kind: "turnResult")
        #expect(result?.text == "done")
    }
}
