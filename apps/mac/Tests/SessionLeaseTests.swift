import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionLeaseTests {
    final class Probe: FollowingSession {
        var started = 0
        var stopped = 0
        func start(after previous: Task<Void, Never>?) { started += 1 }
        func stop() async { stopped += 1 }
    }

    @Test func releaseGoesToTheRegistryTheSessionCameFrom() async {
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
        #expect(made.count == 2)
        #expect(made[0].started == 1)
        // The new registry never saw the key: its first acquire makes its own session.
        _ = new.acquire(1)
        #expect(made.count == 3)
    }

    /// #265: a tab moved to another region is a new view; SwiftUI may run the old one's `onDisappear` (release) before
    /// the new one's `onAppear` (acquire). The scope's agent and terminal registries are warm, so the last release keeps
    /// the session running and the re-acquire gets the same one: no stop, no re-subscribe, in-flight state kept.
    @Test func aTabMovedBetweenRegionsKeepsItsSharedAgentAndTerminalSessions() async {
        let hosts = HostScopeFixtures.hosts()
        let scope = HostScope(connection: hosts.local, isUITesting: false, viewing: { [] })
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let terminal = TerminalID(host: HostID(rawValue: "h"), local: "t")

        let agentLease = SessionLease.acquire(agent, from: scope.agentSessions)
        agentLease.release() // the old view went first
        #expect(scope.agentSessions.existing(agent) === agentLease.session)
        let movedAgent = SessionLease.acquire(agent, from: scope.agentSessions)
        #expect(movedAgent.session === agentLease.session)

        let terminalLease = SessionLease.acquire(terminal, from: scope.terminalSessions)
        terminalLease.release()
        #expect(scope.terminalSessions.existing(terminal) === terminalLease.session)
        let movedTerminal = SessionLease.acquire(terminal, from: scope.terminalSessions)
        #expect(movedTerminal.session === terminalLease.session)

        movedAgent.release()
        movedTerminal.release()
        await hosts.stopAll()
    }

    @Test func aRebuiltScopeHasDistinctRegistries() async throws {
        typealias F = HostScopeFixtures
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let before = try #require(model.scope(for: remote.ref))
        try await hosts.updateHost(remote.remote!.id, url: F.url("studio-2"))
        #expect(await F.eventually { model.scope(for: remote.ref) !== before })
        let after = try #require(model.scope(for: remote.ref))

        #expect(ObjectIdentifier(before) != ObjectIdentifier(after))
        #expect(before.agentSessions !== after.agentSessions)
        #expect(before.diffSessions !== after.diffSessions)
        #expect(before.terminalSessions !== after.terminalSessions)
    }
}
