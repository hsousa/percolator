import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// A controllable `AutoForwardPortSource`: one stream per followed session, counters for follows and releases.
@MainActor
final class FakeAutoForwardPorts: AutoForwardPortSource {
    private(set) var follows: [SessionID] = []
    private(set) var releases: [SessionID] = []
    private var continuations: [SessionID: AsyncStream<Set<UInt16>>.Continuation] = [:]

    func follow(_ session: SessionID) -> AutoForwardFollow {
        follows.append(session)
        let (stream, continuation) = AsyncStream.makeStream(of: Set<UInt16>.self)
        continuations[session] = continuation
        return AutoForwardFollow(ports: stream) { [weak self] in
            self?.releases.append(session)
            continuation.finish()
        }
    }

    func send(_ ports: Set<UInt16>, to session: SessionID) {
        continuations[session]?.yield(ports)
    }
}

/// Polls a main-actor condition (up to ~10 s); wrap in `#expect`, so a timeout records an issue.
@MainActor
func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// `AutoForwarders` over real `PortForwards` (echo tunnel) and a `FakeAutoForwardPorts`; `start` replaces the listener start.
@MainActor
func makeAutoForwarders(
    settings: @escaping @Sendable () -> PortForwardSettings = { AutoForwardersTests.plain },
    start: PortForwards.Start? = nil, retryDelay: Duration = .seconds(2)
) -> (AutoForwarders, PortForwards, FakeAutoForwardPorts) {
    let forwards = PortForwards(
        source: { EchoTunnel() }, settings: { AutoForwardersTests.plain },
        start: start ?? { port, binding, source in
            try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        },
        afterStart: {})
    let ports = FakeAutoForwardPorts()
    return (AutoForwarders(forwards: forwards, ports: ports, settings: settings, retryDelay: retryDelay), forwards, ports)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AutoForwardersTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    nonisolated static let plain = PortForwardSettings(
        sameLocalPort: false, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    private func make(
        settings: @escaping @Sendable () -> PortForwardSettings = { AutoForwardersTests.plain },
        start: PortForwards.Start? = nil
    ) -> (AutoForwarders, PortForwards, FakeAutoForwardPorts) {
        makeAutoForwarders(settings: settings, start: start)
    }

    @Test func theFirstHoldFollowsOnceAndTheLastReleaseReleasesTheFollowOnce() async {
        let (auto, forwards, ports) = make()
        let first = auto.hold(session: Self.session)
        let second = auto.hold(session: Self.session)
        #expect(ports.follows == [Self.session])
        await first.release()
        #expect(ports.releases.isEmpty)
        await second.release()
        #expect(ports.releases == [Self.session])
        // Idempotent: a second release of either hold does nothing.
        await first.release()
        await second.release()
        #expect(ports.releases == [Self.session])
        await auto.closeAll()
        await forwards.closeAll()
    }

    @Test func eachSnapshotLeasesNewPortsAndReleasesVanishedOnes() async {
        let (auto, forwards, ports) = make()
        let hold = auto.hold(session: Self.session)
        ports.send([3000, 4000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000, 4000] })
        ports.send([4000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [4000] })
        await hold.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
        await forwards.closeAll()
    }

    @Test func deniedPortsAndPortZeroAreNeverLeased() async {
        let denying = PortForwardSettings(
            sameLocalPort: false, autoForward: true, denied: PortSet(parsing: "22, 5000-5100"), fallback: nil)
        let (auto, forwards, ports) = make(settings: { denying })
        let hold = auto.hold(session: Self.session)
        ports.send([0, 22, 5050, 3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        ports.send([0, 22, 5050, 3000, 3001], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000, 3001] })
        await hold.release()
        await forwards.closeAll()
    }

    /// The app's adapter turns `DiscoveredServer.port` (Int) into a snapshot: out-of-range values dropped.
    @Test func discoveredServersOutOfRangeAreDropped() {
        func server(_ port: Int) -> DiscoveredServer {
            DiscoveredServer(
                port: port, url: "http://localhost:\(port)", processName: "x", pid: 1,
                source: .terminal(TerminalID(host: Self.host, local: "t")))
        }
        let servers = [-1, 0, 1, 3000, 3000, 65535, 65536, 100_000].map(server)
        #expect(AutoForwarders.ports(of: servers) == [1, 3000, 65535])
    }

    @Test func aFailingLeaseIsRetriedAtTheNextSnapshot() async {
        let failures = Locked(1)
        let (auto, forwards, ports) = make(start: { port, binding, source in
            let fail = failures.withLock { left -> Bool in
                defer { left -= 1 }
                return left > 0
            }
            if fail { throw PortForwardError.listenerFailed }
            return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        })
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { failures.withLock { $0 } < 1 })
        #expect(await forwards.activeRemotePorts.isEmpty)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        await hold.release()
        await forwards.closeAll()
    }

    @Test func autoForwardOffMakesHoldsInert() async {
        let off = PortForwardSettings(
            sameLocalPort: false, autoForward: false, denied: PortSet(parsing: ""), fallback: nil)
        let (auto, forwards, ports) = make(settings: { off })
        let hold = auto.hold(session: Self.session)
        #expect(ports.follows.isEmpty)
        await hold.release()
        #expect(ports.releases.isEmpty)
        await forwards.closeAll()
    }

    /// Edge: the last hold goes while a lease is still starting: that lease is given back once it lands, never kept.
    @Test func aHoldReleasedWhileALeaseIsStartingLeaksNothing() async {
        let gate = OpenGate()
        let entered = Locked(false)
        let (auto, forwards, ports) = make(start: { port, binding, source in
            entered.withLock { $0 = true }
            await gate.wait()
            return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        })
        defer { gate.open() }
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { entered.withLock { $0 } })
        let released = Task { await hold.release() }
        // The session is dropped (and its task cancelled) in the same main-actor turn the release starts.
        #expect(await eventually { auto.followedSessions.isEmpty })
        gate.open()
        await released.value
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(ports.releases == [Self.session])
        await forwards.closeAll()
    }

    @Test func closeAllReleasesEverythingAndLaterHoldsAreInert() async {
        let (auto, forwards, ports) = make()
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        await auto.closeAll()
        #expect(await forwards.activeRemotePorts.isEmpty)
        #expect(ports.releases == [Self.session])
        let later = auto.hold(session: Self.other)
        #expect(ports.follows == [Self.session])
        await later.release()
        // The closed session's hold releasing afterwards is harmless.
        await hold.release()
        #expect(ports.releases == [Self.session])
        await forwards.closeAll()
    }

    @Test func twoSessionsOnOnePortShareOneListener() async {
        let starts = Locked(0)
        let (auto, forwards, ports) = make(start: { port, binding, source in
            starts.withLock { $0 += 1 }
            return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
        })
        let a = auto.hold(session: Self.session)
        let b = auto.hold(session: Self.other)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        ports.send([3000], to: Self.other)
        // The second session's lease lands on the same listener (no second start).
        #expect(await eventually { auto.leasedPorts(of: Self.other) == [3000] })
        #expect(starts.withLock { $0 } == 1)
        await a.release()
        #expect(await forwards.activeRemotePorts == [3000])
        await b.release()
        #expect(await forwards.activeRemotePorts.isEmpty)
        await forwards.closeAll()
    }

    /// A port the daemon stops reporting after a reconnect-quiet period keeps its lease: only a snapshot releases.
    @Test func leasesSurviveAQuietStream() async {
        let (auto, forwards, ports) = make()
        let hold = auto.hold(session: Self.session)
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        // Negative check: nothing to poll for, so give a quiet stream a moment to (wrongly) drop the lease.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await forwards.activeRemotePorts == [3000])
        await hold.release()
        await forwards.closeAll()
    }

    @Test func tabForwardingReleaseReleasesItsHoldAndIsSafeTwice() async {
        let (auto, forwards, ports) = make()
        let tab = TabForwarding(forwards: forwards, autoForward: auto.hold(session: Self.session))
        ports.send([3000], to: Self.session)
        #expect(await eventually { await forwards.activeRemotePorts == [3000] })
        await tab.release()
        #expect(ports.releases == [Self.session])
        #expect(await forwards.activeRemotePorts.isEmpty)
        await tab.release()
        #expect(ports.releases == [Self.session])
        await forwards.closeAll()
    }
}
