import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite struct AgentSessionRegistryTests {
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

    @Test func releasingAnUnknownAgentIsHarmless() {
        let registry = makeRegistry(FakeAgentSource())
        registry.release(Self.agent)
        #expect(registry.useCount(of: Self.agent) == 0)
    }
}
