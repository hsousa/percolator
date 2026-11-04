import Darwin
import Foundation
import Testing
@testable import PercolatorClient

/// Same-port exclusion against plain BSD-socket servers (#278: Node/libuv, Python, Go, Bun, nginx), which
/// Network.framework's own listener rules don't cover. `SO_REUSEADDR|SO_REUSEPORT` stands in for a second Percolator
/// process. Probed (macOS 27): while a forward holds P every BSD bind of P fails with `EADDRINUSE`, wildcards included
/// (only a later wildcard `NWListener` may bind: `PortForwardsLoopbackTests`); any earlier BSD holder of P fails the
/// same-port candidate.
@Suite(.timeLimit(.minutes(1))) struct PortForwardsBSDExclusionTests {
    private static let samePort = PortForwardSettings(
        sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    private func forwards() -> PortForwards {
        PortForwards(
            source: { EchoTunnel() }, settings: { Self.samePort },
            start: { port, binding, source in
                try await ForwardListener.start(remotePort: port, binding: binding, source: source)
            },
            afterStart: {})
    }

    @Test(arguments: BSDListener.Reuse.allCases)
    func aLaterBSDServerCannotBindAHeldPort(reuse: BSDListener.Reuse) async throws {
        let port = try await LocalPortHolder.freePort()
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort == port)
        for address in BSDListener.Address.allCases {
            #expect(
                BSDListener.bindError(port: port, address: address, reuse: reuse) == EADDRINUSE,
                "\(address), \(reuse)")
        }
        try await LocalSocket.expectEcho(port, host: "127.0.0.1")
        try await LocalSocket.expectEcho(port, host: "::1")
        await lease.release()
    }

    /// An earlier BSD server on P (a Node server without a host = dual-stack `[::]`) keeps P: the lease falls back.
    @Test(arguments: BSDListener.Address.allCases, BSDListener.Reuse.allCases)
    func anEarlierBSDServerForcesFallback(address: BSDListener.Address, reuse: BSDListener.Reuse) async throws {
        let port = try await LocalPortHolder.freePort()
        let holder = try BSDListener(port: port, address: address, reuse: reuse)
        defer { holder.close() }
        let f = forwards()
        let lease = try await f.lease(remotePort: port)
        #expect(lease.localPort != port)
        #expect(lease.localPort != 0)
        #expect(!lease.isSamePort)
        try await LocalSocket.expectEcho(lease.localPort, host: "127.0.0.1")
        try await LocalSocket.expectEcho(lease.localPort, host: "::1")
        await f.closeAll()
    }
}
