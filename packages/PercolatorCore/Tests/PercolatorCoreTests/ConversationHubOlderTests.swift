import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The hub's side of a recent-first load (#648): a channel seeded with older history not loaded yet, the older part put
/// before it later, and the item sizes a channel keeps.
@Suite(.timeLimit(.minutes(1))) struct ConversationHubOlderTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let older = ConversationHub.Older(history: OlderHistory(start: 0, end: 100), turnsBefore: Date(timeIntervalSince1970: 50))

    static func prompt(_ text: String) -> ConversationItem {
        .user(UserMessage(id: text, text: text, parentToolUseID: nil))
    }

    static func conversation(_ texts: [String]) -> Conversation {
        var conversation = Conversation()
        conversation.items = texts.map(prompt)
        return conversation
    }

    @Test func aChannelWithOlderHistorySaysMoreUntilItIsPutBefore() async throws {
        let hub = ConversationHub()
        hub.seed(Self.agent, with: Self.conversation(["c", "d"]), older: Self.older)
        let (snapshot, events) = hub.subscribe(Self.agent)
        #expect(snapshot.firstIndex == 0)
        #expect(snapshot.hasMore)
        #expect(hub.page(Self.agent, before: 0, limit: nil).hasMore)
        let (generation, older) = try #require(hub.older(Self.agent))
        #expect(older == Self.older)

        var olderPart = Self.conversation(["a", "b"])
        olderPart.toolResults["t"] = ToolResult(toolUseID: "t", content: "old", isError: false, truncated: false)
        olderPart.info = AgentSessionInfo(conversationID: "x", model: "m", cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        #expect(hub.prependOlder(Self.agent, generation: generation, older: older, conversation: olderPart))
        #expect(hub.older(Self.agent) == nil)
        let whole = hub.conversation(Self.agent)
        #expect(whole.items == ["a", "b", "c", "d"].map(Self.prompt))
        #expect(whole.baseIndex == -2)
        #expect(whole.toolResults["t"]?.content == "old")
        #expect(whole.info?.model == "m")

        let page = hub.page(Self.agent, before: 0, limit: nil)
        #expect(page.firstIndex == -2)
        #expect(page.items == ["a", "b"].map(Self.prompt))
        #expect(!page.hasMore)

        // The follower's stream goes on past the prepend.
        hub.publish(.userMessage(UserMessage(id: "e", text: "e", parentToolUseID: nil)), for: Self.agent)
        var iterator = events.makeAsyncIterator()
        let next = await iterator.next()
        #expect(next?.seq == snapshot.seq + 1)
        #expect(hub.conversation(Self.agent).items.last == Self.prompt("e"))
    }

    @Test func theChannelKeepsWhatItHasOverWhatTheOlderPartSays() throws {
        let hub = ConversationHub()
        var newer = Self.conversation(["c"])
        newer.toolResults["t"] = ToolResult(toolUseID: "t", content: "new", isError: false, truncated: false)
        newer.info = AgentSessionInfo(conversationID: "x", model: "new", cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        hub.seed(Self.agent, with: newer, older: Self.older)
        var olderPart = Self.conversation(["a"])
        olderPart.toolResults["t"] = ToolResult(toolUseID: "t", content: "old", isError: false, truncated: false)
        olderPart.info = AgentSessionInfo(conversationID: "x", model: "old", cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)
        let (generation, older) = try #require(hub.older(Self.agent))
        hub.prependOlder(Self.agent, generation: generation, older: older, conversation: olderPart)
        #expect(hub.conversation(Self.agent).toolResults["t"]?.content == "new")
        #expect(hub.conversation(Self.agent).info?.model == "new")
    }

    @Test func anEmptyOlderPartEndsTheHistoryWhereItIs() throws {
        let hub = ConversationHub()
        hub.seed(Self.agent, with: Self.conversation(["c"]), older: Self.older)
        let (generation, older) = try #require(hub.older(Self.agent))
        #expect(hub.prependOlder(Self.agent, generation: generation, older: older, conversation: Conversation()))
        #expect(!hub.subscribe(Self.agent).snapshot.hasMore)
        #expect(hub.conversation(Self.agent).baseIndex == 0)
    }

    @Test func aStaleOlderPartIsRefused() throws {
        let hub = ConversationHub()
        hub.seed(Self.agent, with: Self.conversation(["c"]), older: Self.older)
        let (generation, older) = try #require(hub.older(Self.agent))
        let other = ConversationHub.Older(history: OlderHistory(start: 0, end: 99), turnsBefore: nil)
        #expect(!hub.prependOlder(Self.agent, generation: generation, older: other, conversation: Self.conversation(["a"])))
        #expect(!hub.prependOlder(Self.agent, generation: generation + 1, older: older, conversation: Self.conversation(["a"])))
        #expect(hub.prependOlder(Self.agent, generation: generation, older: older, conversation: Self.conversation(["a"])))
        // Already put before: a second load of the same part changes nothing.
        #expect(!hub.prependOlder(Self.agent, generation: generation, older: older, conversation: Self.conversation(["a"])))
        #expect(hub.conversation(Self.agent).items.count == 2)

        hub.remove(Self.agent)
        #expect(hub.older(Self.agent) == nil)
        #expect(!hub.prependOlder(Self.agent, generation: generation, older: older, conversation: Self.conversation(["a"])))
        #expect(hub.conversation(Self.agent).items.isEmpty)
    }

    @Test func aChannelMeasuresEachItemOnceUntilItIsDropped() {
        let measures = ConversationWindowTests.MeasureCount()
        let hub = ConversationHub(measure: { item, results in
            measures.count.withLock { $0 += 1 }
            return ConversationWindow.measure(item, results: results)
        })
        hub.seed(Self.agent, with: Self.conversation(["a", "b", "c"]))
        _ = hub.subscribe(Self.agent)
        _ = hub.subscribe(Self.agent)
        _ = hub.page(Self.agent, before: 3, limit: nil)
        #expect(measures.value == 3)

        hub.publish(.userMessage(UserMessage(id: "d", text: "d", parentToolUseID: nil)), for: Self.agent)
        _ = hub.subscribe(Self.agent)
        #expect(measures.value == 4)

        // Archive, clear or eviction drop the channel and its sizes with it.
        hub.remove(Self.agent)
        hub.seed(Self.agent, with: Self.conversation(["a", "b", "c"]))
        _ = hub.subscribe(Self.agent)
        #expect(measures.value == 7)
    }
}
