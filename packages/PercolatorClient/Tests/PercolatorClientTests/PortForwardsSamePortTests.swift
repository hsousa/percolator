import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct PortForwardsSamePortTests {
    private static func settings(
        same: Bool = true, denied: String = "", fallback: ClosedRange<UInt16>? = nil
    ) -> PortForwardSettings {
        PortForwardSettings(sameLocalPort: same, autoForward: true, denied: PortSet(parsing: denied), fallback: fallback)
    }

    private func forwards(_ value: @escaping @Sendable () -> PortForwardSettings) -> PortForwards {
        PortForwards(
            source: { EchoTunnel() }, settings: value,
            start: { port, binding, source in
                try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            },
            afterStart: {})
    }

    private func forwards(_ value: PortForwardSettings) -> PortForwards { forwards { value } }

    private func echoes(_ lease: PortForwardLease) async throws {
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("ping".utf8)))
        #expect(await socket.receive(exactly: 4) == Data("ping".utf8))
        socket.close()
    }

    @Test func bindsTheRemotePortWhenFree() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings())
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort == port)
        #expect(lease.isSamePort)
        try await echoes(lease)
        await lease.release()
    }

    @Test func fallsBackWhenTheRemotePortIsTaken() async throws {
        let holder = try await LocalPortHolder()
        defer { holder.release() }
        let f = forwards(Self.settings())
        let lease = try await f.lease(remotePort: holder.port)
        #expect(lease.localPort != holder.port)
        #expect(lease.localPort != 0)
        #expect(!lease.isSamePort)
        try await echoes(lease)
        await lease.release()
    }

    @Test func fallsBackIntoTheConfiguredRange() async throws {
        let holder = try await LocalPortHolder()
        defer { holder.release() }
        let free = try await LocalPortHolder.freePorts(1)
        let range = free[0]...free[0]
        let f = forwards(Self.settings(fallback: range))
        let lease = try await f.lease(remotePort: holder.port)
        #expect(range.contains(lease.localPort))
        #expect(!lease.isSamePort)
        await lease.release()
    }

    @Test func rangeExhaustedFallsBackToAnyPort() async throws {
        let holder = try await LocalPortHolder()
        defer { holder.release() }
        let inRange = try await LocalPortHolder()
        defer { inRange.release() }
        let f = forwards(Self.settings(fallback: inRange.port...inRange.port))
        let lease = try await f.lease(remotePort: holder.port)
        #expect(lease.localPort != holder.port)
        #expect(lease.localPort != inRange.port)
        #expect(lease.localPort != 0)
        try await echoes(lease)
        await lease.release()
    }

    @Test func sameLocalPortOffUsesAnyPort() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings(same: false))
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort != port)
        #expect(!lease.isSamePort)
        await lease.release()
    }

    @Test func deniedPortSkipsSamePort() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings(denied: "\(port)"))
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort != port)
        await lease.release()
    }

    @Test func settingsChangeAppliesToNewListenersOnly() async throws {
        let ports = try await LocalPortHolder.freePorts(2)
        let current = Locked(Self.settings())
        let f = forwards { current.withLock { $0 } }
        let a = try await f.lease(remotePort: ports[0])
        #expect(a.localPort == ports[0])
        current.withLock { $0 = Self.settings(same: false) }
        let b = try await f.lease(remotePort: ports[1])
        #expect(b.localPort != ports[1])
        let again = try await f.lease(remotePort: ports[0])
        #expect(again.localPort == ports[0])
        #expect(a.isSamePort)
        await again.release()
        await a.release()
        await b.release()
    }

    @Test func sharedLeaseKeepsOneSamePortListener() async throws {
        let port = try await LocalPortHolder.freePort()
        let startCount = Locked(0)
        let f = PortForwards(
            source: { EchoTunnel() }, settings: { Self.settings() },
            start: { port, binding, source in
                startCount.withLock { $0 += 1 }
                return try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            }, afterStart: {})
        let a = try await f.lease(remotePort: port)
        let b = try await f.lease(remotePort: port)
        #expect(a.localPort == port && b.localPort == port)
        #expect(startCount.withLock { $0 } == 1)
        await a.release()
        try await echoes(b)
        await b.release()
    }

    @Test func settingsAreReadOncePerFreshStart() async throws {
        let port = try await LocalPortHolder.freePort()
        let reads = Locked(0)
        let f = forwards {
            reads.withLock { $0 += 1 }
            return Self.settings()
        }
        let a = try await f.lease(remotePort: port)
        let b = try await f.lease(remotePort: port)
        #expect(reads.withLock { $0 } == 1)
        await a.release()
        await b.release()
    }

    /// A fallback leaves no extra listener behind: the taken port stays its holder's, the fallback port frees on close.
    @Test func fallbackLeavesNoListenerBehind() async throws {
        let taken = try await LocalPortHolder()
        defer { taken.release() }
        // A fallback range port, not an any-port one: nothing else in the machine draws it while the test rebinds it.
        let fallback = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings(fallback: fallback...fallback))
        let lease = try await f.lease(remotePort: taken.port)
        let local = lease.localPort
        #expect(local == fallback)
        await f.closeAll()
        let again = try await LocalPortHolder(port: local)
        again.release()
    }

    @Test func releaseFreesTheSamePort() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings())
        let lease = try await f.lease(remotePort: port)
        await lease.release()
        let rebound = try await LocalPortHolder(port: port)
        rebound.release()
    }

    @Test func closeAllWaitsForTheSamePortToClose() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards(Self.settings())
        _ = try await f.lease(remotePort: port)
        await f.closeAll()
        await #expect(throws: (any Error).self) { _ = try await LocalSocket(port: port) }
    }

    @Test func bindingCandidatesOrderSamePortThenRangeThenAny() {
        let binding = ForwardBinding(sameLocalPort: true, fallback: 9000...9005)
        let list = binding.candidates(remotePort: 8080)
        #expect(list.first == 8080)
        #expect(list.last == 0)
        #expect(Set(list.dropFirst().dropLast()) == Set(9000...9005))
        #expect(list == binding.candidates(remotePort: 8080))
        let off = ForwardBinding(sameLocalPort: false, fallback: nil)
        #expect(off.candidates(remotePort: 8080) == [0])
        let wide = ForwardBinding(sameLocalPort: false, fallback: 2000...60000)
        #expect(wide.candidates(remotePort: 1).count == 101)
        let overlap = ForwardBinding(sameLocalPort: true, fallback: 8080...8080)
        #expect(overlap.candidates(remotePort: 8080) == [8080, 0])
    }
}
