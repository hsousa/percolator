import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

/// A daemon's ports stream per follow: `push` yields to the newest follow, `endCurrent` ends it (connection lost).
private final class ScriptedPorts: PortsSource {
    private let streams = Mutex<[AsyncStream<PortsSnapshot>.Continuation]>([])

    var followCount: Int { streams.withLock { $0.count } }

    func follow(ports session: SessionID) async throws -> AsyncStream<PortsSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: PortsSnapshot.self)
        streams.withLock { $0.append(continuation) }
        return stream
    }

    func unsubscribe(ports session: SessionID) async throws {}

    func push(_ ports: [Int], to session: SessionID) {
        let terminal = TerminalID(host: session.host, local: "t")
        let servers = ports.map {
            DiscoveredServer(port: $0, url: "http://localhost:\($0)", processName: "x", pid: 1, source: .terminal(terminal))
        }
        streams.withLock { $0.last }?.yield(PortsSnapshot(sessionID: session, servers: servers))
    }

    func endCurrent() { streams.withLock { $0.last }?.finish() }
}

/// Relays an adapter's snapshots, counting them (so a test knows one reached `AutoForwarders`' stream).
@MainActor private final class CountingPortSource: AutoForwardPortSource {
    let inner: any AutoForwardPortSource
    private(set) var relayed: [Set<UInt16>] = []

    init(_ inner: any AutoForwardPortSource) { self.inner = inner }

    func follow(_ session: SessionID) -> AutoForwardFollow {
        let follow = inner.follow(session)
        let (stream, continuation) = AsyncStream.makeStream(of: Set<UInt16>.self)
        let relay = Task { [weak self] in
            for await snapshot in follow.ports {
                self?.relayed.append(snapshot)
                continuation.yield(snapshot)
            }
            continuation.finish()
        }
        return AutoForwardFollow(ports: stream) {
            relay.cancel()
            continuation.finish()
            follow.release()
        }
    }
}

/// #278: `PortsAutoForwardSource` over a real `PortsSessionRegistry` fed by a scripted daemon.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PortsAutoForwardSourceTests {
    typealias F = HostScopeFixtures
    static let session = SessionID(host: HostID(rawValue: "studio"), local: "s")
    nonisolated static let plain = PortForwardSettings(
        sameLocalPort: false, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    private static func registry(_ daemon: ScriptedPorts) -> PortsSessionRegistry {
        PortsSessionRegistry {
            PortsSession(
                session: $0, source: { daemon }, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)),
                sleep: { _ in })
        }
    }

    @Test func aLiveServersChangeYieldsASnapshot() async {
        let daemon = ScriptedPorts()
        let registry = Self.registry(daemon)
        let counting = CountingPortSource(PortsAutoForwardSource(registry: registry))
        let follow = counting.follow(Self.session)
        let drain = Task { for await _ in follow.ports {} }
        #expect(await F.eventually { daemon.followCount == 1 })
        daemon.push([3000], to: Self.session)
        #expect(await F.eventually { counting.relayed.last == [3000] })
        daemon.push([3000, 70_000, 4000], to: Self.session)
        #expect(await F.eventually { counting.relayed.last == [3000, 4000] })
        follow.release()
        drain.cancel()
        #expect(registry.existing(Self.session) == nil)
    }

    /// Reconnecting yields nothing and the next live snapshot with the same servers keeps the lease (same listener).
    @Test func reconnectingThenLiveWithTheSameServersKeepsTheLease() async throws {
        let daemon = ScriptedPorts()
        let registry = Self.registry(daemon)
        let counting = CountingPortSource(PortsAutoForwardSource(registry: registry))
        let forwards = PortForwards(source: { nil }, settings: { Self.plain })
        let auto = AutoForwarders(forwards: forwards, ports: counting, settings: { Self.plain })
        let hold = auto.hold(session: Self.session)
        #expect(await F.eventually { daemon.followCount == 1 })
        daemon.push([3000], to: Self.session)
        #expect(await Self.eventually { await forwards.activeRemotePorts == [3000] })
        let before = try await Self.localPort(of: 3000, in: forwards)

        daemon.endCurrent()
        let ports = try #require(registry.existing(Self.session))
        #expect(await F.eventually { daemon.followCount == 2 && ports.phase == .reconnecting })
        daemon.push([3000], to: Self.session)
        #expect(await F.eventually { counting.relayed.count == 2 })
        // Barrier: snapshots apply in order, so once this one is applied the identical one before it was too.
        daemon.push([3000, 3001], to: Self.session)
        #expect(await Self.eventually { await forwards.activeRemotePorts == [3000, 3001] })
        // Emission count depends on how `Observations` coalesces the servers/phase writes; the contract is: never an
        // empty or partial set while the list is unchanged, and the final snapshot is the new list.
        #expect(counting.relayed.first == [3000])
        #expect(counting.relayed.last == [3000, 3001])
        #expect(counting.relayed.allSatisfy { $0 == [3000] || $0 == [3000, 3001] })
        #expect(try await Self.localPort(of: 3000, in: forwards) == before)

        await hold.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(registry.existing(Self.session) == nil)
        await forwards.closeAll()
    }

    @Test func releasingAFollowTwiceReleasesTheRegistryEntryOnce() {
        let daemon = ScriptedPorts()
        let registry = Self.registry(daemon)
        let source = PortsAutoForwardSource(registry: registry)
        _ = registry.acquire(Self.session)
        let follow = source.follow(Self.session)
        follow.release()
        follow.release()
        #expect(registry.existing(Self.session) != nil)
        registry.release(Self.session)
        #expect(registry.existing(Self.session) == nil)
    }

    /// The forward's local port, via a probe lease given back at once (it joins the held listener).
    private static func localPort(of port: UInt16, in forwards: PortForwards) async throws -> UInt16 {
        let probe = try await forwards.lease(remotePort: port)
        await probe.release()
        return probe.localPort
    }

    private static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}
