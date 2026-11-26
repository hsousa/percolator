import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// History served from the store (#869): the header, the newest window, pages below it to the start, the last turn result.
@Suite(.timeLimit(.minutes(1))) struct ConversationLogReadTests {
    static let agent = ConversationLogTests.agent
    typealias Log = ConversationLogTests

    static func info(model: String) -> AgentSessionInfo {
        AgentSessionInfo(conversationID: "claude-session-1", model: model, cwd: "/w", permissionMode: nil, slashCommands: [], agentVersion: nil)
    }

    /// `turns` prompt + reply + result turns, the reply calling a tool whose result comes back.
    static func turns(_ count: Int) -> [AgentEvent] {
        (0..<count).flatMap { turn -> [AgentEvent] in
            let use = ToolUse(id: "t\(turn)", name: "Bash", input: .object(["command": .string("ls \(turn)")]))
            return [
                Log.prompt("p\(turn)"),
                .assistantBlocks(AssistantBlocks(messageID: "m\(turn)", parentToolUseID: nil, startIndex: 0, blocks: [.text("r\(turn)"), .toolUse(use)])),
                .toolResult(ToolResult(toolUseID: "t\(turn)", content: "out\(turn)", isError: false, truncated: false)),
                Log.turnEnd(),
            ]
        }
    }

    @Test func theHeaderIsStoredAndTheNewestWindowCarriesIt() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish([.sessionStarted(Self.info(model: "a"))] + Self.turns(1) + [.sessionStarted(Self.info(model: "b"))], for: Self.agent)
        rig.log.recorder.finish(Self.agent)

        let window = try #require(try await rig.log.recent(of: Self.agent, maxBytes: 1 << 20))
        #expect(window.conversation.info?.model == "b")
        #expect(Log.texts(window.conversation) == ["p0", "r0·", "result:done"])
        #expect(window.conversation.baseIndex == 0 && !window.hasOlder)
        #expect(window.conversation.toolResults["t0"]?.content == "out0")
    }

    @Test func pagesReachTheStartOfALongConversation() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish(Self.turns(40), for: Self.agent)
        rig.log.recorder.finish(Self.agent)

        let window = try #require(try await rig.log.recent(of: Self.agent, maxBytes: 2_000))
        #expect(window.hasOlder && window.conversation.baseIndex > 0)
        #expect(window.conversation.baseIndex + window.conversation.items.count == 120)
        var before = window.conversation.baseIndex
        var seen = window.conversation.items.count
        while true {
            let page = try #require(await rig.log.page(window.conversationID, before: before, maxCount: 7, maxBytes: 1 << 20))
            #expect(page.conversation.items.count <= 7)
            #expect(page.conversation.baseIndex + page.conversation.items.count == before)
            // Every tool call on the page brings its result.
            for item in page.conversation.items {
                for id in ConversationWindow.toolUseIDs(in: item) { #expect(page.conversation.toolResults[id] != nil) }
            }
            seen += page.conversation.items.count
            before = page.conversation.baseIndex
            if !page.hasOlder { break }
        }
        #expect(before == 0 && seen == 120)
        #expect(await rig.log.page(window.conversationID, before: 0, maxCount: 7, maxBytes: 1 << 20)?.conversation.items.isEmpty == true)
    }

    @Test func aClearedAgentHasNoWindowAndItsNextConversationStartsAtZero() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        rig.publish(Self.turns(2) + [.conversationCleared], for: Self.agent)
        #expect(try await rig.log.recent(of: Self.agent, maxBytes: 1 << 20) == nil)
        rig.publish(Self.turns(1), for: Self.agent)
        rig.log.recorder.finish(Self.agent)
        let window = try #require(try await rig.log.recent(of: Self.agent, maxBytes: 1 << 20))
        #expect(window.conversation.baseIndex == 0 && Log.texts(window.conversation).first == "p0")
    }

    @Test func noDatabaseReadsNothing() async throws {
        let log = ConversationLog.disabled()
        #expect(try await log.recent(of: Self.agent, maxBytes: 1 << 20) == nil)
        #expect(await log.page("c", before: 3, maxCount: 3, maxBytes: 100) == nil)
        #expect(await log.lastTurnResult(of: Self.agent) == nil)
    }

    @Test func theLastTurnResultIsTheNewestStoredOne() async throws {
        let rig = try await ConversationLogRig()
        defer { rig.temp.remove() }
        #expect(await rig.log.lastTurnResult(of: Self.agent) == nil)
        let ended = Date(timeIntervalSince1970: 1_800_000_100)
        rig.publish(Self.turns(1) + [
            Log.prompt("again"),
            .turnCompleted(TurnResult(isError: false, subtype: "success", text: "last", durationMs: 1, costUSD: nil, endedAt: ended, cacheTTL: 3600)),
        ], for: Self.agent)
        let last = try #require(await rig.log.lastTurnResult(of: Self.agent))
        #expect(last.text == "last" && last.endedAt == ended && last.cacheTTL == 3600)
    }
}
