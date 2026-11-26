import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// A conversation load reads the store (#869): the hub is seeded with the newest stored rows, pages below them come from
/// the store down to position 0, and a clear racing a load never seeds the old rows back.
@Suite(.timeLimit(.minutes(1))) struct StoredHistoryLoadTests {
    typealias Log = ConversationLogTests
    typealias Read = ConversationLogReadTests

    func publish(_ events: [AgentEvent], for agent: AgentID, in f: ManagerFixture) {
        for event in events { f.agents.hub.publish(event, for: agent) }
    }

    @Test func aReloadShowsTheStoredConversationAndItsSettings() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        publish([.sessionStarted(Read.info(model: "stored-model"))] + Read.turns(3), for: agent, in: f)
        await f.agents.discardConversation(agent)

        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(Log.texts(snapshot.conversation).prefix(3) == ["p0", "r0·", "result:done"])
        #expect(snapshot.conversation.items.count == 9 && snapshot.conversation.baseIndex == 0 && !snapshot.hasMore)
        #expect(snapshot.conversation.toolResults["t2"]?.content == "out2")
        #expect(snapshot.conversation.info?.model == "stored-model")
        #expect(await f.store.session(session.id)?.agents[0].effective?.model == "stored-model")
    }

    @Test func anAgentWithNothingStoredLoadsEmpty() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(snapshot.conversation.items.isEmpty && !snapshot.hasMore)
        let page = try await f.agents.history(agent, before: 0, limit: nil)
        #expect(page.items.isEmpty && !page.hasMore)
    }

    @Test func pagesBelowTheLoadedPartComeFromTheStoreDownToTheStart() async throws {
        let f = try await ManagerFixture.make(recentHistoryBytes: 2_000, recordConversations: true)
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        publish(Read.turns(40), for: agent, in: f)
        await f.agents.discardConversation(agent)

        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(snapshot.hasMore && snapshot.conversation.baseIndex > 0)
        #expect(snapshot.conversation.baseIndex + snapshot.conversation.items.count == 120)
        // Live items after the reload take the stored positions after the loaded part.
        publish(Read.turns(1), for: agent, in: f)

        var items = snapshot.conversation.items
        var before = snapshot.conversation.baseIndex
        var hasMore = true
        while hasMore {
            let page = try await f.agents.history(agent, before: before, limit: 7)
            #expect(page.items.count <= 7 && page.firstIndex + page.items.count == before)
            for item in page.items {
                for id in ConversationWindow.toolUseIDs(in: item) { #expect(page.toolResults[id] != nil) }
            }
            items.insert(contentsOf: page.items, at: 0)
            before = page.firstIndex
            hasMore = page.hasMore
        }
        #expect(before == 0 && items.count == 120)
        #expect(Log.texts(Conversation(items: items)).prefix(3) == ["p0", "r0·", "result:done"])

        // The whole stored conversation, live tail included, reads back in hub order.
        let live = await f.agents.conversation(of: agent)
        await f.agents.discardConversation(agent)
        let all = await f.agents.conversations.conversations(of: agent)
        try #require(all.count == 1)
        // Texts: dates round-trip the payload JSON at millisecond precision.
        #expect(Log.texts(Conversation(items: Array(all[0].conversation.items.suffix(live.items.count)))) == Log.texts(live))
        #expect(live.baseIndex + live.items.count == 123)
    }

    /// Rows the recorder still holds (an item after the last turn end, e.g. a silent compaction's notice) are written when
    /// the conversation is evicted, so a reload shows them and later items keep the store's positions.
    @Test func anEvictionWritesTheRowsTheRecorderStillHolds() async throws {
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, recordConversations: true)
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        let notice = AgentNotice(id: "n1", level: .info, text: "Compacted while idle")
        publish(Read.turns(1) + [.notice(notice)], for: agent, in: f)
        #expect(await f.agents.evictIdleConversations() == [agent])

        let snapshot = try await f.agents.subscribe(agent).snapshot
        #expect(Log.texts(snapshot.conversation).last == "notice:Compacted while idle")
        publish(Array(Read.turns(2).suffix(4)), for: agent, in: f)
        let live = await f.agents.conversation(of: agent)
        await f.agents.discardConversation(agent)
        let stored = await f.agents.conversations.conversations(of: agent)
        #expect(stored.first?.conversation.items.count == live.baseIndex + live.items.count)
        #expect(stored.first.map { Log.texts($0.conversation) } == Log.texts(live))
    }

    /// A store that can't be read fails the load (`internalError`) and seeds nothing: an empty conversation would stand
    /// in for the stored one until the next eviction. A page below the loaded part answers empty; touched paths skip it.
    @Test func aStoreThatCantBeReadFailsTheLoadInsteadOfShowingItEmpty() async throws {
        let f = try await ManagerFixture.make(recentHistoryBytes: 2_000, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        publish(Read.turns(40), for: agent, in: f)
        await f.agents.discardConversation(agent)
        let snapshot = try await f.agents.subscribe(agent).snapshot
        try #require(snapshot.hasMore)
        try f.agents.conversations.database?.close()

        let page = try await f.agents.history(agent, before: snapshot.conversation.baseIndex, limit: 7)
        #expect(page.items.isEmpty && !page.hasMore)
        #expect(await f.agents.touchedPaths(in: session.id).isEmpty)
        await f.agents.discardConversation(agent)
        let error = await #expect(throws: ProtocolError.self) { try await f.agents.subscribe(agent) }
        #expect(error?.code == .internalError)
        #expect(!f.agents.hub.isLoaded(agent))
    }

    /// The touched-paths scan reads the rows below the hub in chunks: every chunk counts, the last one included.
    @Test func touchedPathsReadEveryChunkBelowTheLoadedPart() async throws {
        let f = try await ManagerFixture.make(recentHistoryBytes: 500, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let count = AgentSupervisor.touchedPathsChunk + 3
        let reads = (0..<count).flatMap { turn -> [AgentEvent] in
            let read = ToolUse(id: "r\(turn)", name: "Read", input: .object(["file_path": .string("/elsewhere/\(turn).swift")]))
            return [.assistantBlocks(AssistantBlocks(messageID: "m\(turn)", parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(read)]))]
        }
        publish([Log.prompt("look")] + reads + [Log.turnEnd()] + Read.turns(5), for: agent, in: f)
        await f.agents.discardConversation(agent)

        #expect(try await f.agents.subscribe(agent).snapshot.hasMore)
        let paths = await f.agents.touchedPaths(in: session.id)
        #expect((0..<count).allSatisfy { paths.contains("/elsewhere/\($0).swift") })
    }

    /// The read scope (ADR 0004) keeps paths the agent touched in rows below the loaded part.
    @Test func touchedPathsIncludeTheRowsBelowTheLoadedPart() async throws {
        let f = try await ManagerFixture.make(recentHistoryBytes: 2_000, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let read = ToolUse(id: "read-old", name: "Read", input: .object(["file_path": .string("/elsewhere/old.swift")]))
        publish([
            Log.prompt("look"),
            .assistantBlocks(AssistantBlocks(messageID: "m-old", parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(read)])),
            .toolResult(ToolResult(toolUseID: "read-old", content: "x", isError: false, truncated: false)),
            Log.turnEnd(),
        ] + Read.turns(40), for: agent, in: f)
        await f.agents.discardConversation(agent)

        #expect(try await f.agents.subscribe(agent).snapshot.hasMore, "the old read is below the loaded part")
        #expect(await f.agents.touchedPaths(in: session.id).contains("/elsewhere/old.swift"))
        // Read once per channel: a second scan answers the same.
        #expect(await f.agents.touchedPaths(in: session.id).contains("/elsewhere/old.swift"))
    }

    /// A load (subscribe, history) that read the agent before the clear could seed the old rows after the clear removed
    /// the conversation. The clear epoch makes it drop that read and load the cleared agent.
    @Test func aSubscribeRacingTheClearNeverReseedsTheOldConversation() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = "old" }
        publish(Read.turns(1), for: agent, in: f)
        await f.agents.discardConversation(agent)

        let once = Once()
        let manager = f.manager
        // The clear runs inside the load: after the store was read, before the hub is seeded.
        await f.agents.setAfterReadForTesting {
            await once.run { _ = try? await manager.clearAgent(AgentTarget(agentID: agent)) }
        }
        let (snapshot, _) = try await f.agents.subscribe(agent)
        await f.agents.setAfterReadForTesting(nil)

        #expect(snapshot.conversation == Conversation())
        #expect(await f.agents.conversation(of: agent) == Conversation())
        #expect(await f.store.session(session.id)?.agents[0].previousConversationIDs == ["old"], "the clear ran")
    }
}

/// Runs an action the first time it is asked to and never again (a seam that fires on every load must act once).
private actor Once {
    private var done = false
    func run(_ action: @Sendable () async -> Void) async {
        guard !done else { return }
        done = true
        await action()
    }
}
