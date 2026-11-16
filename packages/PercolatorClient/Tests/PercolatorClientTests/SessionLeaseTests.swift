@testable import PercolatorClient
import PercolatorProtocol
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionLeaseTests {
    final class Probe: FollowingSession {
        var started = 0
        var stopped = 0
        func start(after previous: Task<Void, Never>?) { started += 1 }
        func stop() async { stopped += 1 }
    }

    @Test func releaseGoesToTheRegistryTheSessionCameFrom() async throws {
        var made: [Probe] = []
        func registry() -> RefCountedSessions<Int, Probe> {
            RefCountedSessions { _ in
                let probe = Probe()
                made.append(probe)
                return probe
            }
        }
        let old = registry()
        let new = registry() // what a rebuilt HostScope holds
        let lease = SessionLease.acquire(1, from: old)
        _ = new // the view's `host` now points here; the lease must not

        lease.release()
        // Releasing the old lease stopped the old session; a fresh acquire on the old registry starts a new one.
        _ = old.acquire(1)
        try #require(made.count == 2)
        #expect(made[0].started == 1)
        // The new registry never saw the key: its first acquire makes its own session.
        _ = new.acquire(1)
        #expect(made.count == 3)
    }

    @Test func anAgentLeaseReleasesToItsOwnRegistry() async {
        let source = FakeAgentSource()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        func registry() -> AgentSessionRegistry {
            AgentSessionRegistry(warmCapacity: 0) { AgentSession(agent: $0, source: { source }) }
        }
        let old = registry()
        let new = registry()
        let lease = SessionLease.acquire(agent, from: old)
        #expect(old.useCount(of: agent) == 1)
        #expect(old.existing(agent) === lease.session)
        lease.release()
        #expect(old.useCount(of: agent) == 0)
        #expect(old.existing(agent) == nil)
        #expect(new.existing(agent) == nil, "never touched the other registry")
        await old.settle()
    }

    /// #732: `onStopped` names each key whose session stops (last release without warm room, or evicted from warm), so
    /// what the app keeps beside a session (transcript layouts) goes with it; a session kept warm is not stopped.
    @Test func onStoppedNamesEachStoppedKeyButNotAWarmOne() async {
        let registry = RefCountedSessions<Int, Probe>(warmCapacity: 1) { _ in Probe() }
        var stopped: [Int] = []
        registry.onStopped = { stopped.append($0) }
        _ = registry.acquire(1)
        _ = registry.acquire(2)
        registry.release(1)
        #expect(stopped.isEmpty, "1 is warm")
        registry.release(2)
        #expect(stopped == [1], "2 warm evicts the older 1")
        let cold = RefCountedSessions<Int, Probe> { _ in Probe() }
        var coldStopped: [Int] = []
        cold.onStopped = { coldStopped.append($0) }
        _ = cold.acquire(7)
        cold.release(7)
        #expect(coldStopped == [7])
        await registry.settle()
        await cold.settle()
    }

    /// A session without its own `setShown` (#637) keeps running warm as before.
    @Test func aWarmSessionWithoutSetShownKeepsRunning() async {
        let probe = Probe()
        let registry = RefCountedSessions<Int, Probe>(warmCapacity: 1) { _ in probe }
        _ = registry.acquire(1)
        registry.release(1)
        #expect(registry.existing(1) === probe)
        #expect(registry.acquire(1) === probe)
        #expect(probe.started == 1)
        #expect(probe.stopped == 0)
        registry.release(1)
        await registry.settle()
    }
}
