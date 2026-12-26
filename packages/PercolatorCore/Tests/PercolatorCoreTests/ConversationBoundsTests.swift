import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConversationBoundsTests {
    /// A synthetic Claude transcript (not a recorded fixture): `turns` prompt/answer pairs in the line shapes
    /// `ClaudeAdapter` reads in transcript mode, each answer `answerLength` characters (a fork's source file).
    static func transcript(turns: Int, answerLength: Int) -> Data {
        let answer = String(repeating: "a", count: answerLength)
        var text = ""
        for turn in 0 ..< turns {
            text += #"{"type":"user","uuid":"u-\#(turn)","message":{"role":"user","content":"prompt \#(turn)"}}"# + "\n"
            text += #"{"type":"assistant","message":{"id":"msg_\#(turn)","role":"assistant","content":[{"type":"text","text":"\#(answer)"}]}}"# + "\n"
        }
        return Data(text.utf8)
    }

    /// `turns` prompt/answer pairs published through the hub (recorded in the conversation store, ADR 0026), each answer
    /// `answerLength` characters; the loaded conversation is then discarded so the next read comes from the store.
    static func seed(turns: Int, answerLength: Int, for agent: AgentID, in f: ManagerFixture) async {
        let answer = String(repeating: "a", count: answerLength)
        for turn in 0 ..< turns {
            f.agents.hub.publish(.userMessage(UserMessage(id: "u-\(turn)", text: "prompt \(turn)", parentToolUseID: nil)), for: agent)
            f.agents.hub.publish(
                .assistantBlocks(AssistantBlocks(messageID: "msg_\(turn)", parentToolUseID: nil, startIndex: 0, blocks: [.text(answer)])), for: agent
            )
        }
        await f.agents.discardConversation(agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongConversationIsWindowedAndPagesBackToItsStart() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // About 4.9 MB: past the window's byte budget (4 MiB), so the snapshot is a window and the rest comes by pages. It
        // was 17.5 MB (past one frame); parsing that took ~1 s alone and over the 60 s limit in a loaded full run (#662),
        // and the budget, not the frame, is what windows it.
        let turns = 700
        await Self.seed(turns: turns, answerLength: 7000, for: agent, in: f)

        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.hasMore)
        #expect(snapshot.firstIndex > 0)
        let frame = try Envelope.response(id: 1, .conversation(snapshot)).frame()
        #expect(FrameCodec.fits(frame))
        #expect(frame.payload.count <= ConversationWindow.snapshotByteBudget + 64 * 1024)
        // Past the recent read (4 MiB): the older part isn't loaded until a page reaches it.
        #expect(f.agents.hub.older(agent) != nil)

        var items = snapshot.conversation.items
        var before = snapshot.firstIndex
        var more = snapshot.hasMore
        while more {
            let page = try await f.agents.history(agent, before: before, limit: nil)
            #expect(!page.items.isEmpty)
            #expect(page.firstIndex + page.items.count == before)
            items.insert(contentsOf: page.items, at: 0)
            before = page.firstIndex
            more = page.hasMore
        }
        // The hub holds only the loaded part; the store holds it all.
        let full = try #require(await f.agents.conversations.conversations(of: agent).first).conversation
        #expect(full.items.count == 2 * turns)
        // The store's positions start at 0; paging reached them.
        #expect(full.baseIndex == 0)
        #expect(before == full.baseIndex)
        #expect(snapshot.firstIndex + snapshot.conversation.items.count == full.baseIndex + full.items.count)
        #expect(items == full.items)
        guard case let .user(first)? = items.first else { Issue.record("expected the first prompt"); return }
        #expect(first.text == "prompt 0")
    }

    /// Holds a snapshot cut until released, standing in for the ~136 ms a 60k-item conversation takes.
    private final class CutGate: Sendable {
        private let released = DispatchSemaphore(value: 0)
        let entered = Mutex(false)
        /// Set when nobody released the cut in time: the actor was stuck behind it. Bounded so a regression fails instead of hanging.
        let timedOut = Mutex(false)
        func cut(_ conversation: Conversation, _ context: ConversationWindow.Context) -> (conversation: Conversation, hasMore: Bool) {
            entered.withLock { $0 = true }
            if released.wait(timeout: .now() + .seconds(5)) == .timedOut { timedOut.withLock { $0 = true } }
            return ConversationWindow.latest(of: conversation, context: context)
        }
        func release() { released.signal() }
        func pageCut(
            _ conversation: Conversation, _ agent: AgentID, _ before: Int, _ limit: Int?, _ context: ConversationWindow.Context
        ) -> AgentHistoryPage {
            entered.withLock { $0 = true }
            if released.wait(timeout: .now() + .seconds(5)) == .timedOut { timedOut.withLock { $0 = true } }
            return ConversationWindow.page(of: conversation, agent: agent, before: before, limit: limit, context: context)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowHistoryCutDoesNotHoldUpTheSupervisor() async throws {
        let gate = CutGate()
        let f = try await ManagerFixture.make(pageCut: gate.pageCut, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await Self.seed(turns: 2, answerLength: 10, for: agent, in: f)

        let paging = Task { try await f.agents.history(agent, before: 4, limit: nil) }
        #expect(await TerminalProbe.eventually { gate.entered.withLock { $0 } })
        #expect(await f.agents.isProcessRunning(agent) == false)
        #expect(!gate.timedOut.withLock { $0 }, "the supervisor answered only after the cut gave up")

        gate.release()
        #expect(try await paging.value.items.count == 4)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowSnapshotCutDoesNotHoldUpTheSupervisor() async throws {
        let gate = CutGate()
        let f = try await ManagerFixture.make(conversationCut: gate.cut, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await Self.seed(turns: 2, answerLength: 10, for: agent, in: f)

        let subscribing = Task { try await f.agents.subscribe(agent) }
        #expect(await TerminalProbe.eventually { gate.entered.withLock { $0 } })

        // The cut is stuck, yet the actor still answers (every agent's prompts and responds go through it) ...
        #expect(await f.agents.isProcessRunning(agent) == false)
        #expect(await f.agents.conversation(of: agent).items.count == 4)
        // ... and the subscriber is already registered, so nothing published meanwhile is missed.
        #expect(f.agents.hub.subscriberCount(agent) == 1)
        #expect(!gate.timedOut.withLock { $0 }, "the supervisor answered only after the cut gave up")

        gate.release()
        let (snapshot, _) = try await subscribing.value
        #expect(snapshot.conversation.items.count == 4)
    }

    @Test(.timeLimit(.minutes(1)))
    func historyForAnUnknownAgentFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) {
            _ = try await f.agents.history(AgentID(host: ManagerFixture.host, local: "nope"), before: 0, limit: nil)
        }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func historyWithAHostileIndexIsAnEmptyPage() async throws {
        let f = try await ManagerFixture.make(recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await Self.seed(turns: 3, answerLength: 10, for: agent, in: f)

        let low = try await f.agents.history(agent, before: Int.min, limit: Int.min)
        #expect(low.items.isEmpty)
        #expect(!low.hasMore)
        let high = try await f.agents.history(agent, before: Int.max, limit: Int.max)
        #expect(high.items.count == 6)
        #expect(high.firstIndex == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func anIdleConversationIsEvictedAndRebuiltOnTheNextSubscribe() async throws {
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, recordConversations: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await Self.seed(turns: 3, answerLength: 10, for: agent, in: f)

        var follower: AsyncStream<AgentStreamEvent>? = try await f.agents.subscribe(agent).events
        #expect(await f.agents.evictIdleConversations().isEmpty)
        #expect(follower != nil)
        follower = nil
        // The follower leaving restarts the idle clock, so the sweep that notices it keeps the channel; the next drops it.
        #expect(await f.agents.evictIdleConversations().isEmpty)
        #expect(await f.agents.evictIdleConversations() == [agent])
        #expect(!f.agents.hub.isLoaded(agent))

        let (again, _) = try await f.agents.subscribe(agent)
        #expect(again.conversation.items.count == 6)
    }

    /// #1604: the merge queue writes to sessions long idle.
    @Test(.timeLimit(.minutes(1)))
    func aNoticeToAnEvictedConversationKeepsItsHistory() async throws {
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, recordConversations: true)
        defer { f.temp.remove() }
        let agent = try await f.rootSession().agents[0].id
        await Self.seed(turns: 3, answerLength: 10, for: agent, in: f)
        // The first sweep may only notice that the seed's own follower left.
        _ = await f.agents.evictIdleConversations()
        _ = await f.agents.evictIdleConversations()
        #expect(!f.agents.hub.isLoaded(agent))
        await f.agents.post(AgentNotice(level: .info, text: "Landed"), to: agent)
        // On disk while the agent stays idle (#1630): a crash later must not take it back.
        #expect(try await waitFor { try await f.agents.readHistory(HistoryReadParams(agentID: agent)).page.entries.last?.text == "Landed" })
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.items.count == 7)
        guard case .notice(let last)? = snapshot.conversation.items.last else { Issue.record("no notice"); return }
        #expect(last.text == "Landed")
        let gone = AgentID(host: agent.host, local: "gone")
        await f.agents.post(AgentNotice(level: .info, text: "x"), to: gone)
        #expect(!f.agents.hub.isLoaded(gone))
    }

    @Test(.timeLimit(.minutes(1)))
    func aConversationWithARunningProcessIsKept() async throws {
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)

        #expect(await f.agents.isProcessRunning(agent))
        #expect(await f.agents.evictIdleConversations().isEmpty)
        await f.agents.stop([agent])
        #expect(await f.agents.evictIdleConversations() == [agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingForgetsTheAgentsRunnerAndConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let (_, follower) = try await f.agents.subscribe(agent)
        #expect(await f.agents.runnerCount == 1)

        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(await f.agents.runnerCount == 0)
        #expect(!f.agents.hub.isLoaded(agent))
        // The follower's stream ends (whatever it still had queued is delivered first).
        var iterator = follower.makeAsyncIterator()
        while await iterator.next() != nil {}
    }

    @Test func evictionRechecksUnderTheLockAndSparesARecentlyUsedChannel() {
        let hub = ConversationHub()
        let agent = AgentID(host: ManagerFixture.host, local: "a")
        hub.seed(agent, with: Conversation())
        #expect(hub.idleAgents(idleFor: .zero) == [agent])
        // A subscribe between listing and evicting keeps the channel.
        var follower: AsyncStream<AgentStreamEvent>? = hub.subscribe(agent).events
        #expect(!hub.evict(agent, idleFor: .zero))
        #expect(follower != nil)
        follower = nil
        // Used just now: a long timeout spares it, a zero one doesn't.
        hub.touch(agent)
        #expect(hub.idleAgents(idleFor: .seconds(600)).isEmpty)
        #expect(!hub.evict(agent, idleFor: .seconds(600)))
        #expect(hub.evict(agent, idleFor: .zero))
        #expect(!hub.isLoaded(agent))
    }

    @Test(.timeLimit(.minutes(1)))
    func theIdleClockRestartsWhenTheLastFollowerLeaves() async throws {
        let hub = ConversationHub()
        let agent = AgentID(host: ManagerFixture.host, local: "a")
        let timeout = Duration.milliseconds(200)
        hub.seed(agent, with: Conversation())
        var follower: AsyncStream<AgentStreamEvent>? = hub.subscribe(agent).events
        // Watched for longer than the timeout without a turn.
        try await Task.sleep(for: timeout * 2)
        #expect(follower != nil)
        follower = nil
        // The view just closed: the channel gets a full timeout before it goes.
        #expect(hub.idleAgents(idleFor: timeout).isEmpty)
        #expect(!hub.evict(agent, idleFor: timeout))
        try await Task.sleep(for: timeout * 2)
        #expect(hub.evict(agent, idleFor: timeout))
    }
}
