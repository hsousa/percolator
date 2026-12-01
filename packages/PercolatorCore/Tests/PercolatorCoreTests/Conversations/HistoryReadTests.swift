import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// `history.read` (#1150, ADR 0037): a stored conversation rendered as capped text excerpts, paged by position.
@Suite(.timeLimit(.minutes(1))) struct HistoryReadTests {
    static let agent = ConversationLogTests.agent
    static let other = ConversationLogTests.other

    static func use(_ id: String, _ name: String, _ input: JSONValue) -> ContentBlock {
        .toolUse(ToolUse(id: id, name: name, input: input))
    }

    static func result(_ id: String, _ text: String, isError: Bool = false) -> AgentEvent {
        .toolResult(ToolResult(toolUseID: id, content: text, isError: isError, truncated: false))
    }

    static func rig(_ events: [AgentEvent], for agent: AgentID = agent) async throws -> ConversationLogRig {
        let rig = try await ConversationLogRig(providerID: nil)
        rig.publish(events, for: agent)
        rig.log.recorder.finish(agent)
        return rig
    }

    /// `count` prompt/reply pairs: positions 2i (prompt "p<i>") and 2i + 1 (reply "r<i>").
    static func pairs(_ count: Int) -> [AgentEvent] {
        (0..<count).flatMap { [HistorySearchTests.said("p\($0)"), HistorySearchTests.reply("m\($0)", [.text("r\($0)")])] } + [ConversationLogTests.turnEnd()]
    }

    static func read(_ rig: ConversationLogRig, _ params: HistoryReadParams) async throws -> HistoryReadPage {
        try await rig.log.read(params).page
    }

    @Test func aPageRendersPromptsRepliesToolCallsAndNoticesNotSubagentsOrTurnEnds() async throws {
        let rig = try await Self.rig([
            HistorySearchTests.said("fix the build"),
            HistorySearchTests.reply("m1", [.text("Looking."), Self.use("t1", "Bash", .object(["command": .string("swift build")]))]),
            Self.result("t1", "error: missing semicolon", isError: true),
            HistorySearchTests.said("a subagent's prompt", parent: "t1"),
            HistorySearchTests.reply("m2", [.text("a subagent's reply")], parent: "t1"),
            .notice(AgentNotice(level: .info, text: "Compacted", sentAt: ConversationLogTests.stamp)),
            ConversationLogTests.turnEnd(),
        ])
        defer { rig.temp.remove() }
        let page = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        #expect(page.agentID == Self.agent)
        #expect(page.sessionID == ConversationLogRig.session)
        #expect(page.current)
        #expect(page.total == 6)
        #expect(page.entries.map(\.position) == [0, 1, 4])
        #expect(page.entries.map(\.role) == [.user, .assistant, .notice])
        #expect(page.entries.map(\.text) == ["fix the build", "Looking.", "Compacted"])
        #expect(page.entries[0].time != nil)
        let tool = try #require(page.entries[1].tools?.first)
        #expect(tool.name == "Bash")
        #expect(tool.input.contains("swift build"))
        #expect(tool.result == "error: missing semicolon")
        #expect(tool.isError == true)
        #expect(page.earlier == nil)
        #expect(page.later == nil)
    }

    @Test func pagesChainBackAndForwardWithoutGapsOrRepeats() async throws {
        let rig = try await Self.rig(Self.pairs(10))
        defer { rig.temp.remove() }
        let latest = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, limit: 6))
        #expect(latest.entries.map(\.position) == Array(14..<20))
        #expect(latest.later == nil)
        var seen = latest.entries.map(\.position)
        var earlier = latest.earlier
        while let before = earlier {
            let page = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, before: before, limit: 6))
            seen = page.entries.map(\.position) + seen
            earlier = page.earlier
        }
        #expect(seen == Array(0..<20))
        let first = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, after: -1, limit: 6))
        #expect(first.entries.map(\.position) == Array(0..<6))
        #expect(first.earlier == nil)
        let later = try #require(first.later)
        let next = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, after: later, limit: 6))
        #expect(next.entries.map(\.position) == Array(6..<12))
        let around = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, around: 9, limit: 5))
        #expect(around.entries.map(\.position) == Array(7..<12))
        #expect(around.earlier == 7)
        #expect(around.later == 11)
        let past = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, after: 25))
        #expect(past.entries.isEmpty)
    }

    @Test func longTextToolInputAndToolOutputAreCutWithTheOmittedSize() async throws {
        let long = String(repeating: "é", count: HistoryReader.entryTextLimit + 100)
        let output = String(repeating: "o", count: HistoryReader.toolResultLimit + 50)
        let rig = try await Self.rig([
            HistorySearchTests.said(long),
            HistorySearchTests.reply("m1", [Self.use("t1", "Write", .object(["content": .string(String(repeating: "c", count: 5000))]))]),
            Self.result("t1", output),
            ConversationLogTests.turnEnd(),
        ])
        defer { rig.temp.remove() }
        let page = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        let prompt = try #require(page.entries.first)
        #expect(prompt.text.count <= HistoryReader.entryTextLimit + 1)
        #expect(prompt.omittedBytes == 200)
        let tool = try #require(page.entries.last?.tools?.first)
        #expect(tool.input.count <= HistoryReader.toolInputLimit + 1)
        #expect(try #require(tool.result).count <= HistoryReader.toolResultLimit + 1)
        #expect((tool.omittedBytes ?? 0) >= 50 + 5000 - HistoryReader.toolInputLimit)
        #expect(page.entries.allSatisfy { $0.tools?.allSatisfy { $0.result?.hasSuffix("…") ?? true } ?? true })
    }

    @Test func aPageStaysWithinItsByteBudgetAndPagesOnFromWhereItWasCut() async throws {
        let big = String(repeating: "x", count: HistoryReader.entryTextLimit)
        let events = (0..<8).map { HistorySearchTests.said("\($0) " + big) } + [ConversationLogTests.turnEnd()]
        let rig = try await Self.rig(events)
        defer { rig.temp.remove() }
        let latest = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        let bytes = latest.entries.reduce(0) { $0 + $1.text.utf8.count }
        #expect(bytes <= HistoryReader.pageByteBudget)
        #expect(!latest.entries.isEmpty)
        #expect(latest.entries.last?.position == 7)
        let first = try #require(latest.entries.first?.position)
        #expect(latest.earlier == first)
        let forward = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, after: -1))
        #expect(forward.entries.first?.position == 0)
        let last = try #require(forward.entries.last?.position)
        #expect(forward.later == last)
    }

    @Test func aReadAroundAPositionAlwaysHoldsItEvenPastLongEntriesBeforeIt() async throws {
        let big = String(repeating: "x", count: HistoryReader.entryTextLimit)
        let events = (0..<10).map { HistorySearchTests.said("\($0) " + big) } + [HistorySearchTests.said("hit"), ConversationLogTests.turnEnd()]
        let rig = try await Self.rig(events)
        defer { rig.temp.remove() }
        let page = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, around: 10, limit: 20))
        #expect(page.entries.map(\.text).contains("hit"))
        #expect(page.entries.reduce(0) { $0 + $1.text.utf8.count } <= HistoryReader.pageByteBudget)
        // Earlier entries fill the rest of the budget, newest first, and the page chains on without a gap.
        let first = try #require(page.entries.first?.position)
        #expect(first < 10)
        #expect(page.entries.map(\.position) == Array(first...10))
        #expect(page.earlier == first)
        #expect(page.later == nil)
    }

    @Test func aClearedConversationIsReadByIdAndTheAgentNamesItsOpenOne() async throws {
        let rig = try await Self.rig([HistorySearchTests.said("before clear"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let old = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        rig.publish([.conversationCleared, HistorySearchTests.said("after clear"), ConversationLogTests.turnEnd()], for: Self.agent)
        rig.log.recorder.finish(Self.agent)
        let open = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        #expect(open.entries.map(\.text) == ["after clear"])
        #expect(open.current)
        let cleared = try await Self.read(rig, HistoryReadParams(conversationID: old.conversationID))
        #expect(cleared.entries.map(\.text) == ["before clear"])
        #expect(!cleared.current)
        let bySession = try await Self.read(rig, HistoryReadParams(sessionID: ConversationLogRig.session))
        #expect(bySession.conversationID == open.conversationID)
    }

    @Test func requestsThatNameNothingDisagreeOrAnchorTwiceAreRefused() async throws {
        let rig = try await Self.rig([HistorySearchTests.said("hello"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        rig.publish([HistorySearchTests.said("other's"), ConversationLogTests.turnEnd()], for: Self.other)
        rig.log.recorder.finish(Self.other)
        let mine = try await Self.read(rig, HistoryReadParams(agentID: Self.agent))
        func code(_ params: HistoryReadParams) async -> ProtocolError.Code? {
            do { _ = try await rig.log.read(params); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
        }
        #expect(await code(HistoryReadParams()) == .invalidRequest)
        #expect(await code(HistoryReadParams(agentID: Self.agent, around: 1, before: 2)) == .invalidRequest)
        #expect(await code(HistoryReadParams(agentID: Self.agent, before: -1)) == .invalidRequest)
        #expect(await code(HistoryReadParams(agentID: Self.other, conversationID: mine.conversationID)) == .notFound)
        #expect(await code(HistoryReadParams(sessionID: SessionID(host: ConversationLogRig.host, local: "nope"), conversationID: mine.conversationID)) == .notFound)
        #expect(await code(HistoryReadParams(conversationID: "missing")) == .notFound)
        #expect(await code(HistoryReadParams(agentID: AgentID(host: ConversationLogRig.host, local: "never"))) == .notFound)
        #expect(try await rig.log.read(HistoryReadParams(agentID: Self.agent)).projectID == ConversationLogRig.project.description)
        // A row whose owner ids this build can't read names nothing to page.
        let store = try #require(await rig.log.store)
        _ = try store.openConversation(
            for: ConversationOwner(agentID: "unreadable", sessionID: "unreadable", projectID: "p", provider: "claude"), newID: "odd", at: .now
        )
        #expect(await code(HistoryReadParams(conversationID: "odd")) == .notFound)
    }

    @Test func pagesReadPastRunsOfSkippedRowsInBothDirections() async throws {
        let subagent = (0..<70).map { HistorySearchTests.said("sub \($0)", parent: "t1") }
        let rig = try await Self.rig([HistorySearchTests.said("first")] + subagent + [HistorySearchTests.said("last"), ConversationLogTests.turnEnd()])
        defer { rig.temp.remove() }
        let forward = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, after: -1, limit: 2))
        #expect(forward.entries.map(\.position) == [0, 71])
        #expect(forward.later == nil, "the trailing turn end is covered too")
        let latest = try await Self.read(rig, HistoryReadParams(agentID: Self.agent, limit: 2))
        #expect(latest.entries.map(\.text) == ["first", "last"])
        #expect(latest.earlier == nil && latest.later == nil)
    }
}
