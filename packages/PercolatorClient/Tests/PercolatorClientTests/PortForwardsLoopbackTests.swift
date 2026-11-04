import Foundation
import Network
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// A forward listens on loopback v4 and v6 (#278): a local server on either family fails the same-port candidate,
/// a same-port forward answers on both, closing frees both, and no privileged port is ever bound.
@Suite(.timeLimit(.minutes(1))) struct PortForwardsLoopbackTests {
    private static let samePort = PortForwardSettings(
        sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    private func forwards(start: @escaping PortForwards.Start = Self.realStart) -> PortForwards {
        PortForwards(source: { EchoTunnel() }, settings: { Self.samePort }, start: start, afterStart: {})
    }

    private static let realStart: PortForwards.Start = { port, binding, source in
        try await ForwardListener.start(remotePort: port, binding: binding, source: source)
    }

    private func echoes(_ port: UInt16, host: String) async throws {
        try await LocalSocket.expectEcho(port, host: host)
    }

    /// `host` nil = dual-stack `[::]`.
    private func fallsBack(whenHeldOn host: String?) async throws {
        let port = try await LocalPortHolder.freePort()
        let holder = try await LocalPortHolder(port: port, host: host)
        defer { holder.release() }
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort != port)
        #expect(lease.localPort != 0)
        #expect(!lease.isSamePort)
        try await echoes(lease.localPort, host: "127.0.0.1")
        try await echoes(lease.localPort, host: "::1")
        await f.closeAll()
    }

    @Test func aServerOnIPv6LoopbackForcesFallback() async throws {
        try await fallsBack(whenHeldOn: "::1")
    }

    @Test func aDualStackServerForcesFallback() async throws {
        try await fallsBack(whenHeldOn: nil)
    }

    @Test func aServerOnEveryIPv4InterfaceForcesFallback() async throws {
        try await fallsBack(whenHeldOn: "0.0.0.0")
    }

    @Test func aSamePortForwardAnswersOnBothLoopbacks() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort == port)
        try await echoes(port, host: "127.0.0.1")
        try await echoes(port, host: "::1")
        await lease.release()
    }

    /// A dev server started on this Mac after the forward cannot take the port on either family (WebKit tries `::1`
    /// first: a later `::1` server would load this Mac's page under the host's URL).
    @Test func aLaterLocalServerCannotTakeAHeldPort() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort == port)
        for host in ["127.0.0.1", "::1"] {
            await #expect(throws: (any Error).self, "\(host)") {
                try await LocalPortHolder(port: port, host: host).close()
            }
        }
        // A wildcard NWListener (0.0.0.0, [::]) may still bind (a BSD one does not), but loopback stays the forward's
        // (the more specific address wins).
        for host in ["0.0.0.0", nil] as [String?] {
            let wildcard = try? await LocalPortHolder(port: port, host: host)
            try await echoes(port, host: "127.0.0.1")
            try await echoes(port, host: "::1")
            await wildcard?.close()
        }
        await lease.release()
    }

    @Test func releaseFreesBothLoopbacks() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort == port)
        await lease.release()
        let v4 = try await LocalPortHolder(port: port, host: "127.0.0.1")
        await v4.close()
        let v6 = try await LocalPortHolder(port: port, host: "::1")
        v6.release()
    }

    @Test func closeAllFreesBothLoopbacks() async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards()
        _ = try await f.lease(remotePort: port)
        await f.closeAll()
        await #expect(throws: (any Error).self) { _ = try await LocalSocket(port: port, host: "127.0.0.1") }
        await #expect(throws: (any Error).self) { _ = try await LocalSocket(port: port, host: "::1") }
    }

    /// No IPv6 loopback (seam: `::1` replaced by an address no interface has → `EADDRNOTAVAIL`): v4 alone still forwards.
    @Test func withoutIPv6LoopbackTheIPv4ListenerAloneForwards() async throws {
        let port = try await LocalPortHolder.freePort()
        let forward = try await ForwardListener.start(
            remotePort: port, binding: ForwardBinding(sameLocalPort: true, fallback: nil), seams: .init(secondHost: "fd00::dead:beef"),
            source: { EchoTunnel() })
        #expect(forward.localPort == port)
        try await echoes(port, host: "127.0.0.1")
        forward.stop()
        await forward.closed()
        let again = try await LocalPortHolder(port: port)
        again.release()
    }

    @Test func onlyMissingIPv6LoopbackErrorsDegrade() {
        #expect(ForwardListener.noIPv6Loopback(.posix(.EADDRNOTAVAIL)))
        #expect(ForwardListener.noIPv6Loopback(.posix(.EAFNOSUPPORT)))
        #expect(!ForwardListener.noIPv6Loopback(.posix(.EADDRINUSE)))
        #expect(!ForwardListener.noIPv6Loopback(.posix(.EACCES)))
        #expect(!ForwardListener.noIPv6Loopback(nil))
    }

    /// A privileged remote port never binds its own number here (the host picks it): it gets a fallback port.
    @Test func privilegedPortsNeverBindTheirOwnNumber() async throws {
        let bindings = Locked<[ForwardBinding]>([])
        let f = forwards { port, binding, source in
            bindings.withLock { $0.append(binding) }
            return try await Self.realStart(port, binding, source)
        }
        let lease = try await f.lease(remotePort: 80)
        #expect(lease.localPort != 80)
        #expect(lease.localPort >= 1024)
        #expect(bindings.withLock { $0 } == [ForwardBinding(sameLocalPort: false, fallback: nil)])
        let high = try await f.lease(remotePort: 1023)
        #expect(high.localPort != 1023)
        await f.closeAll()
    }
}
