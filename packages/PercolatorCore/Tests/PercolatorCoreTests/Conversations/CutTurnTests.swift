import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// #1610: a window that starts inside a turn names the turn's prompt, from the rows in memory or the stored ones.
@Suite(.timeLimit(.minutes(1))) struct CutTurnTests {
    typealias Log = ConversationLogTests

    static func user(_ id: String, parent: String? = nil, midTurn: Bool? = nil) -> UserMessage {
        UserMessage(id: id, text: id, parentToolUseID: parent, midTurn: midTurn)
    }
    static func reply(_ id: String, _ text: String = "r") -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)]))
    }
    static func conversation(_ events: [AgentEvent], base: Int = 0) -> Conversation {
        var conversation = Conversation(baseIndex: base)
        for event in events { conversation.apply(event) }
        return conversation
    }

    // MARK: The walk back

    @Test func aWindowInsideATurnFindsItsPromptPastMessagesThatStartNone() {
        let c = Self.conversation([
            .userMessage(Self.user("u")), Self.reply("a"), .userMessage(Self.user("sub", parent: "t")),
            .userMessage(Self.user("mid", midTurn: true)), Self.reply("b"), Self.reply("c"),
            .userMessage(UserMessage(id: "i", text: "[Request interrupted by user]", parentToolUseID: nil)), Self.reply("d"),
        ], base: 10)
        #expect(ConversationWindow.cutTurn(of: c, from: 15, hasOlder: true) == .found(CutTurn(prompt: Self.user("u"))))
        #expect(ConversationWindow.cutTurn(of: c, from: 17, hasOlder: true) == .found(CutTurn(prompt: Self.user("u"))), "past an interrupt marker")
        #expect(ConversationWindow.cutTurn(of: c, from: 13, hasOlder: true) == .found(CutTurn(prompt: Self.user("u"))), "starts on a message the turn read")
    }

    @Test func aWindowOnAPromptOrWithNothingBeforeItIsWhole() {
        let c = Self.conversation([Self.reply("a"), .userMessage(Self.user("u")), Self.reply("b")])
        #expect(ConversationWindow.cutTurn(of: c, from: 1, hasOlder: true) == .none)
        #expect(ConversationWindow.cutTurn(of: c, from: 0, hasOlder: false) == .none)
        #expect(ConversationWindow.cutTurn(of: c, from: 0, hasOlder: true) == .below(resultIndex: nil))
        for start in [-5, 3, Int.max] { #expect(ConversationWindow.cutTurn(of: c, from: start, hasOlder: true) == .none) }
        #expect(ConversationWindow.cutTurn(of: Conversation(), from: 0, hasOlder: true) == .none)
    }

    /// Work after a turn's result is a turn the agent began on its own: the newest result is where it started.
    @Test func aTurnTheAgentBeganNamesTheResultBeforeIt() {
        let events = [Log.turnEnd(), Self.reply("w1"), Log.turnEnd(), Self.reply("w2"), Self.reply("w3")]
        let c = Self.conversation([.userMessage(Self.user("u")), Self.reply("a")] + events, base: 4)
        #expect(ConversationWindow.cutTurn(of: c, from: 10, hasOlder: false) == .found(CutTurn(prompt: Self.user("u"), resultIndex: 8)))
        let cut = Self.conversation(events, base: 6)
        #expect(ConversationWindow.cutTurn(of: cut, from: 10, hasOlder: true) == .below(resultIndex: 8))
    }

    // MARK: Snapshots and pages

    /// A turn of `replies` 100-byte replies after a short finished one; `recent` bytes are loaded from the store.
    func fixture(replies: Int, recent: Int, woken: Bool = false) async throws -> (ManagerFixture, AgentID) {
        let f = try await ManagerFixture.make(recentHistoryBytes: recent, recordConversations: true)
        let agent = try await f.rootSession().agents[0].id
        var events: [AgentEvent] = [.userMessage(Self.user("u0")), Self.reply("r0"), Log.turnEnd(), .userMessage(Self.user("u1"))]
        if woken { events += [Self.reply("own"), Log.turnEnd()] }
        events += (0 ..< replies).map { Self.reply("m\($0)", String(repeating: "x", count: 100)) }
        for event in events { f.agents.hub.publish(event, for: agent) }
        await f.agents.discardConversation(agent)
        return (f, agent)
    }

    @Test func aSnapshotAndItsPagesNameThePromptUntilAPageHoldsIt() async throws {
        let (f, agent) = try await fixture(replies: 40, recent: 2_000)
        defer { f.temp.remove() }
        let snapshot = try await f.agents.subscribe(agent).snapshot
        try #require(snapshot.firstIndex > 14)
        #expect(snapshot.cutTurn?.prompt.id == "u1" && snapshot.cutTurn?.resultIndex == nil)
        let inside = try await f.agents.history(agent, before: snapshot.firstIndex, limit: 5)
        #expect(inside.cutTurn?.prompt.id == "u1")
        let holding = try await f.agents.history(agent, before: 6, limit: 3)
        #expect(holding.firstIndex == 3 && holding.cutTurn == nil, "it starts on the prompt")
        let first = try await f.agents.history(agent, before: 3, limit: 1)
        #expect(first.firstIndex == 2 && first.cutTurn?.prompt.id == "u0")
        // A page inside the loaded part.
        let loaded = try await f.agents.history(agent, before: snapshot.firstIndex + 4, limit: 2)
        #expect(loaded.items.count == 2 && loaded.cutTurn?.prompt.id == "u1")
    }

    @Test func aStoredResultAfterThePromptIsNamed() async throws {
        let (f, agent) = try await fixture(replies: 40, recent: 2_000, woken: true)
        defer { f.temp.remove() }
        let cut = try await f.agents.subscribe(agent).snapshot.cutTurn
        #expect(cut?.prompt.id == "u1" && cut?.resultIndex == 5)
    }

    @Test func aConversationShownWholeHasNone() async throws {
        let (f, agent) = try await fixture(replies: 3, recent: AgentSupervisor.defaultRecentHistoryBytes)
        defer { f.temp.remove() }
        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(snapshot.firstIndex == 0 && snapshot.cutTurn == nil)
    }

    /// The loaded conversation still shows when the store can't say whose turn it starts in.
    @Test func aStoreThatCantBeReadLeavesItOut() async throws {
        let (f, agent) = try await fixture(replies: 40, recent: 2_000)
        defer { f.temp.remove() }
        _ = try await f.agents.subscribe(agent)
        try f.agents.conversations.database?.close()
        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(!snapshot.conversation.items.isEmpty && snapshot.cutTurn == nil)
    }
}
