import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionClearTests {
    static let agent = AgentSessionTests.agent

    static func task(_ id: String) -> AgentTask {
        AgentTask(id: id, runID: "r", kind: .command, title: id, startedAt: Date(timeIntervalSince1970: 100))
    }

    static let full = Conversation(
        info: AgentSessionInfo(conversationID: "c", model: "m", cwd: nil, permissionMode: nil, slashCommands: ["compact", "review"], agentVersion: nil),
        items: [.user(UserMessage(id: "u", text: "hi", parentToolUseID: nil))],
        pendingRequests: [PermissionRequest(id: "r1", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)],
        tasks: [task("a")], baseIndex: 4
    )

    func makeSession(_ source: FakeAgentSource) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    /// `FakeAgentSource.follows` isn't observable, so `waitUntil` can't watch it: poll for the second follow, then for `live`.
    func secondFollow(_ source: FakeAgentSource, _ session: AgentSession) async {
        while source.follows < 2 { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
        await waitUntil { session.phase == .live }
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventEmptiesItemsTasksAndPendingRequestsButKeepsTheCommandList() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Self.full, seq: 1, hasMore: true), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.conversation.items.count == 1)
        #expect(session.hasMore)
        #expect(session.slashCommands == ["compact", "review"])

        feed.yield(AgentSessionTests.event(2, .conversationCleared))
        await waitUntil { session.conversation.items.isEmpty }
        #expect(session.conversation == Conversation())
        #expect(session.tasks.isEmpty)
        #expect(session.conversation.pendingRequests.isEmpty)
        #expect(session.hasMore == false)
        // The conversation's own `info` is gone, but claude's commands are still known for the router and the popover.
        #expect(session.slashCommands == ["compact", "review"])

        // The fold carries on from empty.
        feed.yield(AgentSessionTests.event(3, AgentSessionTests.user("u2", "again")))
        await waitUntil { session.conversation.items.count == 1 }
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResubscribeAfterTheClearStartsFromTheEmptySnapshotAndStillRemembersTheCommands() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, secondFeed) = FakeAgentSource.makeStream()
        defer { secondFeed.finish() }
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Self.full, seq: 1), first))
        // The second snapshot carries an item, so waiting for it proves the resubscribe happened (an empty conversation would
        // also be what the clear event leaves behind).
        let later = AgentSessionTests.snapshot(seq: 9, items: [.user(UserMessage(id: "u2", text: "later", parentToolUseID: nil))])
        source.enqueue(.stream(later, second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.yield(AgentSessionTests.event(2, .conversationCleared))
        firstFeed.finish()
        await secondFollow(source, session)
        await waitUntil { session.conversation.items == later.conversation.items }
        #expect(session.conversation.pendingRequests.isEmpty && session.tasks.isEmpty)
        #expect(session.slashCommands == ["compact", "review"])
        await session.stop()
    }

    /// Only a stream that ends right after `conversationCleared` is the daemon's doing: one that delivers
    /// another event first and then ends plainly is a failure, and backs off.
    @Test(.timeLimit(.minutes(1)))
    func aStreamThatEndsAfterAnotherEventBacksOffInsteadOfResubscribing() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        feed.yield(AgentSessionTests.event(2, .conversationCleared))
        feed.yield(AgentSessionTests.event(3, AgentSessionTests.user("u2", "again")))
        feed.finish()
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Self.full, seq: 1), stream))
        let backoffs = Mutex(0)
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero,
            backoff: Backoff(initial: .seconds(3600), maximum: .seconds(3600)),
            sleep: { duration in
                guard duration >= .seconds(60) else { return }
                backoffs.withLock { $0 += 1 }
                try await Task.sleep(for: duration)
            })
        session.start()
        while backoffs.withLock({ $0 }) == 0 { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
        #expect(source.follows == 1)
        #expect(session.phase == .reconnecting)
        await session.stop()
    }

    /// The daemon ends the stream on purpose after `conversationCleared`: the follower resubscribes at once, not after the
    /// backoff. The backoff here is an hour; only the (zero) flush sleep returns, so a session that waited it would hang.
    @Test(.timeLimit(.minutes(1)))
    func theNextSnapshotArrivesWithoutWaitingTheBackoff() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, secondFeed) = FakeAgentSource.makeStream()
        defer { secondFeed.finish() }
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Self.full, seq: 1), first))
        // The second snapshot carries an item so that its arrival (not the clear event's emptying) is what the test waits for.
        let later = AgentSessionTests.snapshot(seq: 9, items: [.user(UserMessage(id: "u2", text: "later", parentToolUseID: nil))])
        source.enqueue(.stream(later, second))
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero,
            backoff: Backoff(initial: .seconds(3600), maximum: .seconds(3600)),
            sleep: { duration in if duration >= .seconds(60) { try await Task.sleep(for: duration) } })
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.yield(AgentSessionTests.event(2, .conversationCleared))
        firstFeed.finish()
        await waitUntil { session.conversation.items == later.conversation.items }
        #expect(source.follows == 2)
        await session.stop()
    }

    /// Streams that end on a clear and deliver nothing else can't make the follower spin: the fourth end waits the backoff.
    @Test(.timeLimit(.minutes(1)))
    func repeatedDaemonEndsWithNothingElseFallBackToTheBackoffAfterThree() async {
        let source = FakeAgentSource()
        for seq in 1...4 {
            let (stream, feed) = FakeAgentSource.makeStream()
            feed.yield(AgentSessionTests.event(UInt64(seq) + 1, .conversationCleared))
            feed.finish()
            source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Conversation(), seq: 0), stream))
        }
        let backoffs = Mutex(0)
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero,
            backoff: Backoff(initial: .seconds(3600), maximum: .seconds(3600)),
            sleep: { duration in
                guard duration >= .seconds(60) else { return }
                backoffs.withLock { $0 += 1 }
                try await Task.sleep(for: duration)
            })
        session.start()
        while backoffs.withLock({ $0 }) == 0 { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
        #expect(source.follows == 4)
        #expect(session.phase == .reconnecting)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSnapshotWithoutACommandListNeverErasesTheRememberedOne() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, secondFeed) = FakeAgentSource.makeStream()
        defer { secondFeed.finish() }
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Self.full, seq: 1), first))
        let later = AgentSessionTests.snapshot(seq: 5, items: [.user(UserMessage(id: "u3", text: "later", parentToolUseID: nil))])
        source.enqueue(.stream(later, second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.finish()
        await waitUntil { session.conversation.items == later.conversation.items }
        #expect(session.conversation.info == nil)
        #expect(session.slashCommands == ["compact", "review"])
        await session.stop()
    }
}
