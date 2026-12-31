import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
import PercolatorStore
@testable import PercolatorCore

/// Windows and pages for a peer that takes markers in place of larger tool results (#1704), and `agent.toolResults`.
@Suite(.timeLimit(.minutes(1))) struct LeftOutResultsTests {
    static let agent = ConversationWindowTests.agent
    static let context = ConversationWindow.Context(leavesOutResults: true)

    /// `count` calls `t<n>`, each with `bytes` of output.
    static func conversation(_ count: Int, bytes: Int = 10_000, name: String = "Bash") -> Conversation {
        var conversation = Conversation()
        for index in 0 ..< count {
            let use = ToolUse(id: "t\(index)", name: name, input: .object([:]))
            conversation.items.append(.assistant(AssistantMessage(id: "m\(index)", parentToolUseID: nil, blocks: [.toolUse(use)])))
            conversation.toolResults["t\(index)"] = ToolResult(
                toolUseID: "t\(index)", content: String(repeating: "x", count: bytes), isError: index == 0, truncated: false
            )
        }
        return conversation
    }

    static func leftOut(_ results: [String: ToolResult]) -> [String] {
        results.filter { $0.value.leftOut == true }.keys.sorted()
    }

    @Test func aWindowKeepsEveryItemAndFillsTheRoomWithTheNewestResults() {
        let full = Self.conversation(8)
        let window = ConversationWindow.latest(of: full, budget: 32_000, context: Self.context)
        #expect(!window.hasMore && window.conversation.items == full.items)
        #expect(Self.leftOut(window.conversation.toolResults) == ["t0", "t1", "t2", "t3", "t4"])
        #expect(window.conversation.toolResults["t7"] == full.toolResults["t7"])
        #expect(window.conversation.toolResults["t0"]?.isError == true, "a failed step still shows as one")
        // A peer that knows no markers gets fewer items, each with its result.
        let older = ConversationWindow.latest(of: full, budget: 32_000)
        #expect(older.hasMore && Self.leftOut(older.conversation.toolResults).isEmpty)
    }

    @Test func aWindowWithRoomForEverythingLeavesNothingOut() {
        let full = Self.conversation(8)
        #expect(ConversationWindow.latest(of: full, context: Self.context).conversation == full)
    }

    @Test func aPageLeavesLargerResultsOutAndKeepsSmallOnesAndGeneratedImages() {
        let page = ConversationWindow.page(of: Self.conversation(4), agent: Self.agent, before: 4, limit: nil, context: Self.context)
        #expect(page.items.count == 4 && Self.leftOut(page.toolResults) == ["t0", "t1", "t2", "t3"])
        for kept in [Self.conversation(4, bytes: 100), Self.conversation(4, name: "ImageGeneration")] {
            let page = ConversationWindow.page(of: kept, agent: Self.agent, before: 4, limit: nil, context: Self.context)
            #expect(page.toolResults == kept.toolResults)
        }
    }

    /// The two kinds of peers don't evict each other's sizes.
    @Test func sizesWithAndWithoutResultsAreKeptSideBySide() {
        let measures = ConversationWindowTests.MeasureCount()
        let sizes = measures.sizes()
        let full = Self.conversation(4)
        for _ in 0 ..< 3 {
            _ = ConversationWindow.page(of: full, agent: Self.agent, before: 4, limit: nil, context: .init(sizes: sizes))
            _ = ConversationWindow.page(of: full, agent: Self.agent, before: 4, limit: nil, context: .init(sizes: sizes, leavesOutResults: true))
        }
        #expect(measures.value == 8)
    }

    @Test func anAnswerStopsAtItsBudgetAndNamesTheRest() {
        let results = Self.conversation(4).toolResults
        let first = ConversationWindow.toolResults(["t2", "gone", "t0", "t1"], in: results, budget: 21_000)
        #expect(first.results.map(\.toolUseID) == ["t2", "t0"] && first.remaining == ["t1"])
        let least = ConversationWindow.toolResults(["t2", "t0"], in: results, budget: 1)
        #expect(least.results.map(\.toolUseID) == ["t2"] && least.remaining == ["t0"])
        #expect(ConversationWindow.toolResults(["gone"], in: results) == AgentToolResults(results: []))
    }

    @Test func resultsComeFromMemoryAndFromTheStoreBelowIt() async throws {
        let f = try await ManagerFixture.make(recentHistoryBytes: 2_000, recordConversations: true)
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        for event in ConversationLogReadTests.turns(40) { f.agents.hub.publish(event, for: agent) }
        await f.agents.discardConversation(agent)
        let loaded = try await f.agents.subscribe(agent).snapshot.conversation
        try #require(loaded.toolResults["t39"] != nil && loaded.toolResults["t0"] == nil)

        let handler = RequestHandlerTests().handler(f)
        let response = await handler.handle(.agentToolResults(AgentToolResultsParams(agentID: agent, toolUseIDs: ["t0", "nope", "t39"])))
        guard case let .toolResults(answer) = response else { Issue.record("got \(response)"); return }
        #expect(answer.results.map(\.content) == ["out0", "out39"] && answer.remaining.isEmpty)

        let many = (0 ..< AgentToolResultsParams.maxCount).map { "x\($0)" } + ["t1"]
        #expect(try await f.agents.toolResults(AgentToolResultsParams(agentID: agent, toolUseIDs: many)).remaining == ["t1"])

        try f.agents.conversations.database?.close()
        let error = await #expect(throws: ProtocolError.self) {
            try await f.agents.toolResults(AgentToolResultsParams(agentID: agent, toolUseIDs: ["t0"]))
        }
        #expect(error?.code == .internalError)
        let missing = AgentID(host: ManagerFixture.host, local: "nope")
        let unknown = await #expect(throws: ProtocolError.self) {
            try await f.agents.toolResults(AgentToolResultsParams(agentID: missing, toolUseIDs: ["t0"]))
        }
        #expect(unknown?.code == .notFound)
    }

    // MARK: Which peers get markers

    @Test(arguments: [(265, false), (266, true)]) func onlyAPeerThatKnowsMarkersGetsThem(version: Int, leavesOut: Bool) async throws {
        let params = AgentHistoryParams(agentID: Self.agent, before: 0, limit: nil)
        guard case let .agentHistory(meant) = DaemonServer.asMeant(.agentHistory(params), peerVersion: version) else {
            Issue.record("another request"); return
        }
        #expect(meant.leavesOutResults == leavesOut)

        let conversations = ScriptedConversations()
        await conversations.enqueue(.failure(ProtocolError(code: .notFound, message: "")))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        var client = try await EnvelopeClient.connect(to: rig.socket, version: version)
        try await client.send(1, .agentSubscribe(AgentTarget(agentID: Self.agent)))
        while let envelope = try await client.next() {
            if case .response(1, _) = envelope { break }
        }
        #expect(await conversations.leftOutResults == [leavesOut])
        client.connection.cancel()
        await rig.server.stop()
    }

    /// End to end: the app's session over a real server shows every step and fetches an older one's output.
    @MainActor @Test func aSessionFetchesWhatItsWindowLeftOut() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        // 60 results of 30,000 characters: well past the snapshot's 1 MiB.
        for index in 0 ..< 60 {
            let use = ToolUse(id: "t\(index)", name: "Bash", input: .object([:]))
            f.agents.hub.publish(.assistantBlocks(AssistantBlocks(messageID: "m\(index)", parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(use)])), for: agent)
            f.agents.hub.publish(.toolResult(ToolResult(
                toolUseID: use.id, content: "\(index) " + String(repeating: "x", count: 30_000), isError: false, truncated: false)), for: agent)
        }
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let server = DaemonServer(socketPath: socket, handler: RequestHandlerTests().handler(f), hub: EventHub(), conversations: f.agents)
        try await server.start()
        let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        let session = AgentSession(agent: agent, source: { client })
        session.start()
        while session.phase != .live, !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.conversation.items.count == 60 && !session.hasMore)
        #expect(session.conversation.toolResults["t59"]?.content.hasPrefix("59 ") == true)
        #expect(session.conversation.toolResults["t0"]?.leftOut == true)
        await session.loadToolResults(["t0", "t1"])?.value
        #expect(session.conversation.toolResults["t0"]?.content.hasPrefix("0 ") == true)
        #expect(session.conversation.toolResults["t1"]?.content.count == 30_002)
        await session.stop()
        await client.close()
        await server.stop()
    }
}
