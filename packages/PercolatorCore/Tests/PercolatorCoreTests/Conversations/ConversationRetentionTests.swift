import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import PercolatorStore
import Testing

/// The daemon's paths into the store (#868): fork copies rows to the cut, clear starts a new conversation, archive keeps
/// rows, project removal and a failed create's removal delete them.
@Suite(.timeLimit(.minutes(1))) struct ConversationRetentionTests {
    static func reply(_ id: String, _ text: String) -> [AgentEvent] {
        [.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)]))]
    }

    /// Two turns of the source agent, live: the middle reply ends the first.
    static func twoTurns() -> [AgentEvent] {
        [ConversationLogTests.prompt("first")] + reply(ManagerFixture.middleReply, "middle")
            + [ConversationLogTests.turnEnd(), ConversationLogTests.prompt(ManagerFixture.laterPrompt)]
            + reply(ManagerFixture.lastReply, "last") + [ConversationLogTests.turnEnd()]
    }

    func publish(_ events: [AgentEvent], for agent: AgentID, in f: ManagerFixture) {
        for event in events { f.agents.hub.publish(event, for: agent) }
    }

    @Test func aForkCopiesTheRowsThroughTheForkedTurn() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let sourceAgent = source.agents[0].id
        publish(Self.twoTurns(), for: sourceAgent, in: f)

        let fork = try await f.fork(source).session
        let forkAgent = try #require(fork.agents.first)
        let stored = await f.agents.conversations.conversations(of: forkAgent.id)
        let sourceStored = await f.agents.conversations.conversations(of: sourceAgent)
        #expect(stored.count == 1)
        #expect(stored.first.map { ConversationLogTests.texts($0.conversation) } == ["first", "middle", "result:done"])
        #expect(stored.first?.record.parentID == sourceStored.first?.record.id)
        #expect(stored.first?.record.cutPosition == 2)
        #expect(stored.first?.record.providerConversationID == forkAgent.conversationID)
        #expect(stored.first?.record.owner.sessionID == fork.id.description)
        // The source keeps all of its rows.
        #expect(sourceStored.first.map { ConversationLogTests.texts($0.conversation).count } == 6)

        // The fork's own next items follow the copied ones.
        publish([ConversationLogTests.prompt("next"), ConversationLogTests.turnEnd()], for: forkAgent.id, in: f)
        let after = await f.agents.conversations.conversations(of: forkAgent.id)
        #expect(after.first.map { ConversationLogTests.texts($0.conversation) } == ["first", "middle", "result:done", "next", "result:done"])
    }

    /// The forked turn ends without a `turnResult` (a crash, or a prompt sent after an interrupt that wrote none): the
    /// cut stops at its exit or before the next prompt, never at a later turn's result.
    @Test(arguments: [
        (ConversationLogTests.exit(), ["first", "middle", "exit"]),
        (nil, ["first", "middle"]),
        // A subagent's prompt belongs to the turn.
        (.userMessage(UserMessage(id: "sub", text: "sub", parentToolUseID: "toolu_1", sentAt: ConversationLogTests.stamp)),
         ["first", "middle", "sub"]),
    ] as [(AgentEvent?, [String])])
    func aForkOfATurnWithoutAResultStopsAtItsEnd(end: AgentEvent?, expected: [String]) async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        let events = [ConversationLogTests.prompt("first")] + Self.reply(ManagerFixture.middleReply, "middle") + (end.map { [$0] } ?? [])
            + [ConversationLogTests.prompt(ManagerFixture.laterPrompt)] + Self.reply(ManagerFixture.lastReply, "last")
            + [ConversationLogTests.turnEnd()]
        publish(events, for: source.agents[0].id, in: f)

        let fork = try await f.fork(source).session
        let stored = await f.agents.conversations.conversations(of: fork.agents[0].id)
        #expect(stored.first.map { ConversationLogTests.texts($0.conversation) } == expected)
    }

    /// A fork failing after its rows were copied (source archived meanwhile) leaves none behind.
    @Test func aFailedForkLeavesNoRows() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)
        publish(Self.twoTurns(), for: source.agents[0].id, in: f)
        let manager = f.manager
        await manager.setBeforeForkInsertForTesting {
            _ = try? await manager.archiveSession(SessionArchiveParams(sessionID: source.id, removeWorktree: false, force: true))
        }

        await #expect(throws: (any Error).self) { try await f.fork(source) }
        let database = try #require(f.agents.conversations.database)
        // Only the source's conversation is left in the project.
        #expect(try ConversationStore(database).deleteConversations(projectID: source.projectID.description) == 1)
    }

    /// A reply the store never saw (history from before it): the fork starts with no rows, named by its provider id.
    @Test func aForkOfUnstoredHistoryStartsEmpty() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let source = try await f.rootSession()
        try await f.installForkSource(source)

        let fork = try await f.fork(source).session
        let stored = await f.agents.conversations.conversations(of: fork.agents[0].id)
        #expect(stored.count == 1)
        #expect(stored.first?.conversation.items.isEmpty == true)
        #expect(stored.first?.record.parentID == nil)
        #expect(stored.first?.record.providerConversationID == fork.agents[0].conversationID)
    }

    @Test func clearStartsANewConversationAndKeepsTheOld() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = "00000000-0000-4000-8000-0000000000c1" }
        publish([ConversationLogTests.prompt("before"), ConversationLogTests.turnEnd()], for: agent, in: f)

        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        publish([ConversationLogTests.prompt("after"), ConversationLogTests.turnEnd()], for: agent, in: f)

        let stored = await f.agents.conversations.conversations(of: agent)
        #expect(stored.map { ConversationLogTests.texts($0.conversation) } == [["before", "result:done"], ["after", "result:done"]])
        #expect(stored.first?.record.endedAt != nil && stored.last?.record.endedAt == nil)
    }

    @Test func archiveKeepsRowsAndProjectRemovalDeletesThem() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let kept = try await f.rootSession(named: "kept")
        let archived = try await f.rootSession(named: "archived")
        publish([ConversationLogTests.prompt("a"), ConversationLogTests.turnEnd()], for: kept.agents[0].id, in: f)
        publish([ConversationLogTests.prompt("b"), ConversationLogTests.turnEnd()], for: archived.agents[0].id, in: f)

        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: archived.id, removeWorktree: false, force: true))
        #expect(await f.agents.conversations.conversations(of: archived.agents[0].id).count == 1)

        _ = try await f.manager.removeProject(kept.projectID, removeWorktrees: false, force: true)
        #expect(await f.agents.conversations.conversations(of: kept.agents[0].id).isEmpty)
        #expect(await f.agents.conversations.conversations(of: archived.agents[0].id).isEmpty)
    }

    @Test func aSessionDeleteTakesOnlyThatSessionsRows() async throws {
        let rig = try await ConversationLogRig(owners: { agent in
            ConversationOwner(
                agentID: agent.description, sessionID: agent == ConversationLogTests.agent ? "test:doomed" : "test:other",
                projectID: ConversationLogRig.project.description, provider: "claude"
            )
        })
        defer { rig.temp.remove() }
        rig.publish([ConversationLogTests.prompt("x"), ConversationLogTests.turnEnd()], for: ConversationLogTests.agent)
        rig.publish([ConversationLogTests.prompt("y"), ConversationLogTests.turnEnd()], for: ConversationLogTests.other)

        await rig.log.deleteConversations(sessionID: SessionID(host: ConversationLogRig.host, local: "doomed"))
        #expect(await rig.stored(ConversationLogTests.agent).isEmpty)
        #expect(await rig.stored(ConversationLogTests.other).count == 1)
        // Its agent writing again (a straggler) opens a fresh conversation, never one with the deleted positions.
        rig.publish([ConversationLogTests.prompt("z"), ConversationLogTests.turnEnd()], for: ConversationLogTests.agent)
        #expect(await rig.stored(ConversationLogTests.agent).map(ConversationLogTests.texts) == [["z", "result:done"]])
    }
}
