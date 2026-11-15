import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionRegistryTests {
    static let agent = AgentSessionTests.agent

    func makeRegistry(_ source: FakeAgentSource) -> AgentSessionRegistry {
        AgentSessionRegistry { AgentSession(agent: $0, source: { source }, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1))) }
    }

    @Test(.timeLimit(.minutes(1)))
    func viewsOnTheSameAgentShareOneSessionAndOneSubscription() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), stream))
        let registry = makeRegistry(source)
        let first = registry.acquire(Self.agent)
        let second = registry.acquire(Self.agent)
        #expect(first === second)
        await waitUntil { first.phase == .live }
        #expect(source.follows == 1)
        registry.release(Self.agent)
        await registry.settle()
        #expect(registry.useCount(of: Self.agent) == 1)
        #expect(source.recorded.calls == ["follow"])
        registry.release(Self.agent)
        await registry.settle()
        #expect(registry.useCount(of: Self.agent) == 0)
        #expect(source.recorded.calls == ["follow", "unsubscribe"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aReopenedAgentSubscribesAfterThePreviousUnsubscribe() async {
        let source = FakeAgentSource()
        let (first, _) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), first))
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 2), second))
        let registry = makeRegistry(source)
        let old = registry.acquire(Self.agent)
        await waitUntil { old.phase == .live }
        registry.release(Self.agent)
        let reopened = registry.acquire(Self.agent)
        #expect(reopened !== old)
        await waitUntil { reopened.phase == .live }
        #expect(source.recorded.calls == ["follow", "unsubscribe", "follow"])
        registry.release(Self.agent)
        await registry.settle()
    }

    func makeWarmRegistry(_ source: FakeAgentSource, capacity: Int) -> AgentSessionRegistry {
        AgentSessionRegistry(warmCapacity: capacity) {
            AgentSession(agent: $0, source: { source }, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWarmAgentKeepsItsLoadedConversationWhenReopened() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), stream))
        let registry = makeWarmRegistry(source, capacity: 2)
        let first = registry.acquire(Self.agent)
        await waitUntil { first.phase == .live }
        registry.release(Self.agent)
        await registry.settle()
        #expect(registry.warmKeys == [Self.agent])
        let again = registry.acquire(Self.agent)
        #expect(again === first)
        #expect(again.phase == .live) // no loading state on the way back
        #expect(registry.warmKeys.isEmpty)
        #expect(registry.useCount(of: Self.agent) == 1)
        #expect(source.recorded.calls == ["follow"])
        registry.release(Self.agent)
    }

    @Test(.timeLimit(.minutes(1)))
    func theOldestWarmAgentIsStoppedBeyondTheCapacity() async {
        let source = FakeAgentSource()
        let other = AgentID(host: Self.agent.host, local: "b")
        let (streamA, _) = FakeAgentSource.makeStream()
        let (streamB, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), streamA))
        source.enqueue(.stream(ConversationSnapshot(agentID: other, conversation: Conversation(), seq: 1), streamB))
        let registry = makeWarmRegistry(source, capacity: 1)
        let a = registry.acquire(Self.agent)
        await waitUntil { a.phase == .live }
        let b = registry.acquire(other)
        await waitUntil { b.phase == .live }
        registry.release(Self.agent)
        registry.release(other)
        await registry.settle()
        #expect(registry.warmKeys == [other])
        #expect(source.recorded.calls.filter { $0 == "unsubscribe" }.count == 1)
        // The evicted agent starts over when it comes back.
        let (streamA2, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 2), streamA2))
        #expect(registry.acquire(Self.agent) !== a)
        registry.release(Self.agent)
    }

    @Test func anUnbalancedReleaseOfAWarmAgentIsHarmless() async {
        let source = FakeAgentSource()
        let registry = makeWarmRegistry(source, capacity: 2)
        _ = registry.acquire(Self.agent)
        registry.release(Self.agent)
        registry.release(Self.agent)
        #expect(registry.warmKeys == [Self.agent])
        #expect(registry.useCount(of: Self.agent) == 0)
    }

    @Test func releasingAnUnknownAgentIsHarmless() {
        let registry = makeRegistry(FakeAgentSource())
        registry.release(Self.agent)
        #expect(registry.useCount(of: Self.agent) == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func existingFindsAHeldOrWarmSessionWithoutTakingAUse() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), stream))
        let registry = makeRegistry(source)
        #expect(registry.existing(Self.agent) == nil)
        let held = registry.acquire(Self.agent)
        #expect(registry.existing(Self.agent) === held)
        #expect(registry.useCount(of: Self.agent) == 1)
        registry.release(Self.agent)
        await registry.settle()
        #expect(registry.existing(Self.agent) == nil)
    }

    /// #637: a warm session has no view, so it stops publishing until a view takes it again.
    @Test func aWarmAgentIsHiddenUntilAcquiredAgain() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), stream))
        let registry = makeWarmRegistry(source, capacity: 2)
        let session = registry.acquire(Self.agent)
        #expect(session.isShown)
        _ = registry.acquire(Self.agent)
        registry.release(Self.agent)
        #expect(session.isShown, "another view still holds it")
        registry.release(Self.agent)
        #expect(!session.isShown)
        #expect(registry.existing(Self.agent)?.isShown == false, "existing takes no use")
        _ = registry.acquire(Self.agent)
        #expect(session.isShown)
        registry.release(Self.agent)
        await registry.settle()
    }

    @Test func aSessionWithoutWarmCapacityIsNeverHidden() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(AgentSessionTests.snapshot(seq: 1), stream))
        let registry = makeRegistry(source)
        let session = registry.acquire(Self.agent)
        registry.release(Self.agent)
        await registry.settle()
        #expect(session.isShown)
    }
}
