import Foundation
import Observation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// How `AgentSession` publishes (#637): in place without copying the items, every event through one flush, and nothing
/// while hidden (warm with no view) until it is shown again.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionPublishTests {
    typealias Fixtures = AgentSessionTests

    static func start(_ id: String = "m") -> AgentEvent { .messageStarted(MessageStart(messageID: id, parentToolUseID: nil)) }
    static func block() -> AgentEvent { .blockStarted(BlockStart(messageID: "m", index: 0, block: .text(""))) }
    static func task(_ id: String) -> AgentEvent { .taskUpdated(AgentSessionTaskTests.task(id)) }

    func makeSession(_ source: FakeAgentSource, clock: ManualClock? = nil) -> AgentSession {
        AgentSession(
            agent: Fixtures.agent, source: { source }, flushInterval: clock == nil ? .zero : .milliseconds(33),
            backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)),
            sleep: { duration in
                if let clock { try await clock.sleep(for: duration) } else { try await Task.sleep(for: duration) }
            }
        )
    }

    /// Suspends until `condition` holds, for state no observation reports (events taken while hidden).
    func poll(_ condition: () -> Bool) async {
        while !condition(), !Task.isCancelled { await Task.yield() }
    }

    /// Counts the observation changes of everything a transcript view reads.
    func track(_ session: AgentSession, into count: ChangeCount) {
        withObservationTracking {
            _ = session.conversation
            _ = session.conversationRevision
            _ = session.tasks
            _ = session.slashCommands
            _ = session.stoppingTasks
            _ = session.questionDrafts
        } onChange: {
            count.add()
        }
    }

    @Test func streamingFlushesNeverCopyTheItems() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1, items: [.user(UserMessage(id: "u", text: "hi", parentToolUseID: nil))]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Fixtures.event(2, Self.start()))
        feed.yield(Fixtures.event(3, Self.block()))
        let started = session.conversationRevision
        await waitUntil { !session.conversation.items.isEmpty && session.conversationRevision > started }
        await poll { session.pendingEventCount == 0 }
        let storage = session.itemsBufferAddress
        for seq in UInt64(4) ..< 10 {
            let before = session.conversationRevision
            feed.yield(Fixtures.event(seq, Fixtures.delta("x")))
            await waitUntil { !session.conversation.items.isEmpty && session.conversationRevision > before }
            #expect(session.itemsBufferAddress == storage, "flush \(seq) copied the items")
        }
        guard case .assistant(let message) = session.conversation.items.last else { Issue.record("not assistant"); return }
        #expect(message.blocks == [.text("xxxxxx")])
        await session.stop()
    }

    @Test func nonDeltaEventsWaitForTheFlush() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let clock = ManualClock()
        let session = makeSession(source, clock: clock)
        session.start()
        await waitUntil { session.phase == .live }
        let before = session.conversationRevision
        feed.yield(Fixtures.event(2, Fixtures.user("u0", "one")))
        feed.yield(Fixtures.event(3, Self.start()))
        feed.yield(Fixtures.event(4, Fixtures.user("u1", "two")))
        await poll { session.pendingEventCount == 3 }
        await clock.waitForSleepers(1)
        #expect(session.conversation.items.isEmpty)
        #expect(session.conversationRevision == before)
        clock.advance(by: .milliseconds(33))
        await waitUntil { session.conversationRevision == before + 1 }
        #expect(session.conversation.items.count == 3)
        #expect(session.conversationChanges(since: before) == ConversationChanges(items: IndexSet(0 ..< 3)))
        await session.stop()
    }

    @Test func aHiddenSessionPublishesNothingUntilShown() async throws {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Fixtures.event(2, Self.start()))
        feed.yield(Fixtures.event(3, Self.block()))
        await waitUntil { session.conversation.items.count == 1 }
        let seen = session.conversationRevision

        session.setShown(false)
        let changes = ChangeCount()
        track(session, into: changes)
        feed.yield(Fixtures.event(4, Fixtures.delta("hel")))
        feed.yield(Fixtures.event(5, Fixtures.delta("lo")))
        feed.yield(Fixtures.event(6, Fixtures.user("u", "next")))
        await poll { session.pendingEventCount == 3 }
        // Long enough for a flush that shouldn't be scheduled.
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(changes.value == 0)
        #expect(session.conversationRevision == seen)

        session.setShown(true)
        #expect(changes.value == 1)
        #expect(session.conversationRevision == seen + 1)
        try #require(session.conversation.items.count == 2)
        guard case .assistant(let message) = session.conversation.items[0] else { Issue.record("not assistant"); return }
        #expect(message.blocks == [.text("hello")])
        #expect(session.conversationChanges(since: seen) == ConversationChanges(items: IndexSet(0 ..< 2)))
        // What was held back is a catch-up, not live output, until the next live publish.
        #expect(session.isCatchingUp)
        feed.yield(Fixtures.event(7, Fixtures.user("v", "more")))
        await waitUntil { session.conversation.items.count == 3 }
        #expect(!session.isCatchingUp)
        await session.stop()
    }

    @Test func showingWithNothingNewPublishesNothing() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setShown(false)
        let changes = ChangeCount()
        track(session, into: changes)
        let revision = session.conversationRevision
        session.setShown(true)
        #expect(changes.value == 0)
        #expect(session.conversationRevision == revision)
        #expect(!session.isCatchingUp)
        await session.stop()
    }

    @Test func aHiddenSessionFoldsSilentlyPastTheLimit() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Fixtures.event(2, Self.start()))
        feed.yield(Fixtures.event(3, Self.block()))
        await waitUntil { session.conversation.items.count == 1 }
        let seen = session.conversationRevision
        session.setShown(false)
        let changes = ChangeCount()
        track(session, into: changes)
        let limit = AgentSession.hiddenFoldLimit
        for seq in 0 ..< UInt64(limit - 1) { feed.yield(Fixtures.event(10 + seq, Fixtures.delta("x"))) }
        await poll { session.pendingEventCount == limit - 1 }
        // The limit-th event folds them all; the three after it wait.
        for seq in 0 ..< UInt64(4) { feed.yield(Fixtures.event(1000 + seq, Fixtures.delta("x"))) }
        await poll { session.pendingEventCount == 3 }
        #expect(changes.value == 0)
        #expect(session.conversationRevision == seen)
        session.setShown(true)
        #expect(changes.value == 1)
        guard case .assistant(let message) = session.conversation.items.first else { Issue.record("not assistant"); return }
        #expect(message.blocks == [.text(String(repeating: "x", count: limit + 3))])
        #expect(session.conversationChanges(since: seen) == ConversationChanges(items: IndexSet([0])))
        await session.stop()
    }

    @Test func aHiddenSessionKeepsItsTasksCurrent() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setShown(false)
        let revision = session.conversationRevision
        feed.yield(Fixtures.event(2, Fixtures.user("u", "go")))
        feed.yield(Fixtures.event(3, Self.task("a")))
        await waitUntil { session.tasks.map(\.id) == ["a"] }
        // The task count is live; the conversation waits until shown.
        #expect(session.conversationRevision == revision)
        session.setShown(true)
        #expect(session.conversation.items.count == 1)
        #expect(session.conversation.tasks.map(\.id) == ["a"])
        await session.stop()
    }

    @Test func aSnapshotWhileHiddenWaitsUntilShown() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), first))
        source.enqueue(.stream(Fixtures.snapshot(seq: 9, items: [.user(UserMessage(id: "u", text: "later", parentToolUseID: nil))]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setShown(false)
        let revision = session.conversationRevision
        firstFeed.yield(Fixtures.event(2, Fixtures.user("old", "superseded")))
        firstFeed.finish()
        await poll { source.follows == 2 && session.phase == .live }
        #expect(session.conversationRevision == revision)
        session.setShown(true)
        #expect(session.conversation.items == [.user(UserMessage(id: "u", text: "later", parentToolUseID: nil))])
        #expect(session.conversationChanges(since: revision) == nil)
        await session.stop()
    }

    /// Counts the observation changes of what an agent surface reads outside its transcript (#638).
    func trackSurface(_ session: AgentSession, into count: ChangeCount) {
        withObservationTracking {
            _ = session.pendingRequests
            _ = session.hasItems
            _ = session.tasks
            _ = session.phase
        } onChange: {
            count.add()
        }
    }

    @Test func aStreamedReplyWakesNoSurfaceReader() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Fixtures.event(2, Self.start()))
        feed.yield(Fixtures.event(3, Self.block()))
        await waitUntil { session.conversation.items.count == 1 }
        #expect(session.hasItems)
        let changes = ChangeCount()
        trackSurface(session, into: changes)
        for seq in UInt64(4) ..< 10 {
            let before = session.conversationRevision
            feed.yield(Fixtures.event(seq, Fixtures.delta("x")))
            await waitUntil { session.conversationRevision > before }
        }
        #expect(changes.value == 0)
        await session.stop()
    }

    @Test func pendingRequestsAndItemsWakeTheirReadersWhenTheyChange() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(!session.hasItems)
        #expect(session.pendingRequests.isEmpty)

        let items = ChangeCount()
        withObservationTracking { _ = session.hasItems } onChange: { items.add() }
        feed.yield(Fixtures.event(2, Fixtures.user("u", "go")))
        await waitUntil { session.hasItems }
        #expect(items.value == 1)

        let requests = ChangeCount()
        withObservationTracking { _ = session.pendingRequests } onChange: { requests.add() }
        feed.yield(Fixtures.event(3, Fixtures.request("r")))
        await waitUntil { session.pendingRequests.map(\.id) == ["r"] }
        #expect(requests.value == 1)

        let resolved = ChangeCount()
        withObservationTracking { _ = session.pendingRequests } onChange: { resolved.add() }
        feed.yield(Fixtures.event(4, .permissionResolved(PermissionResolution(requestID: "r", outcome: .allowed))))
        await waitUntil { session.pendingRequests.isEmpty }
        #expect(resolved.value == 1)

        let cleared = ChangeCount()
        withObservationTracking { _ = session.hasItems } onChange: { cleared.add() }
        feed.yield(Fixtures.event(5, .conversationCleared))
        await waitUntil { !session.hasItems }
        #expect(cleared.value == 1)
        await session.stop()
    }

    @Test func aTurnEndOrExitClearsPendingRequests() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Fixtures.event(2, Fixtures.request("r")))
        await waitUntil { session.pendingRequests.map(\.id) == ["r"] }
        // A re-request under the same id replaces it.
        let replaced = PermissionRequest(id: "r", toolName: "Edit", toolUseID: nil, input: .null, description: nil, questions: nil)
        feed.yield(Fixtures.event(3, .permissionRequested(replaced)))
        await waitUntil { session.pendingRequests == [replaced] }
        feed.yield(Fixtures.event(4, .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1, costUSD: nil))))
        await waitUntil { session.pendingRequests.isEmpty }
        feed.yield(Fixtures.event(5, Fixtures.request("s")))
        await waitUntil { session.pendingRequests.map(\.id) == ["s"] }
        feed.yield(Fixtures.event(6, .processExited(ProcessExit(status: 0, signaled: false, message: nil))))
        await waitUntil { session.pendingRequests.isEmpty }
        await session.stop()
    }

    @Test func aSnapshotSetsPendingRequestsAndItems() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        var snapshot = Fixtures.snapshot(seq: 1, items: [.user(UserMessage(id: "u", text: "hi", parentToolUseID: nil))])
        snapshot.conversation.pendingRequests = [
            PermissionRequest(id: "r", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)
        ]
        source.enqueue(.stream(snapshot, stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.hasItems)
        #expect(session.pendingRequests.map(\.id) == ["r"])
        await session.stop()
    }

    @Test func aHiddenSessionCatchesUpItsSurfaceValuesWhenShown() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setShown(false)
        feed.yield(Fixtures.event(2, Fixtures.user("u", "go")))
        feed.yield(Fixtures.event(3, Fixtures.request("r")))
        await poll { session.pendingEventCount == 2 }
        #expect(!session.hasItems)
        #expect(session.pendingRequests.isEmpty)
        session.setShown(true)
        #expect(session.hasItems)
        #expect(session.pendingRequests.map(\.id) == ["r"])
        await session.stop()
    }

    @Test func stopWhileHiddenDropsWhatWasPending() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setShown(false)
        feed.yield(Fixtures.event(2, Fixtures.user("u", "go")))
        await poll { session.pendingEventCount == 1 }
        await session.stop()
        #expect(source.recorded.calls == ["follow", "unsubscribe"])
    }
}

final class ChangeCount: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}
