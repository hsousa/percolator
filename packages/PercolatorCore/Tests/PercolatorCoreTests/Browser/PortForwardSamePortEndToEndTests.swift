import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The daemon's real dialer with the remote port renumbered: the "host" and this Mac are one machine here, so the target
/// server listens on another port and a forward can bind the remote port's own number locally (#278).
struct RenumberingDialer: PortDialing {
    let map: [UInt16: UInt16]

    func dial(port: UInt16, address: LoopbackAddress, timeout: Duration) async throws -> any PortSocket {
        try await NetworkPortDialer().dial(port: map[port] ?? port, address: address, timeout: timeout)
    }
}

/// Same-port forwarding (#278) through the real chain (`DaemonServer` + `PortTunnel` + `DaemonClient` + `PortForwards`).
@Suite(.timeLimit(.minutes(1))) struct PortForwardSamePortEndToEndTests {
    private static let samePort = PortForwardSettings(
        sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)

    private static func fixture(remote: UInt16, target: UInt16) async throws -> TunnelFixture {
        try await TunnelFixture.start(
            settings: { Self.samePort },
            portTunnel: PortTunnelConfiguration(dialer: RenumberingDialer(map: [remote: target])))
    }

    private static func fetch(_ port: UInt16, _ path: String) async throws -> String {
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func aFreeRemotePortIsBoundUnderItsOwnNumberAndReachesTheHost() async throws {
        let http = try await LoopbackHTTPServer.start { .text("host \($0.path)") }
        defer { http.stop() }
        let remote = try await freePort()
        let f = try await Self.fixture(remote: remote, target: http.port)
        let lease = try await f.forwards.lease(remotePort: remote)
        #expect(lease.localPort == remote)
        #expect(lease.isSamePort)
        #expect(try await Self.fetch(remote, "/same") == "host /same")
        #expect(http.snapshot.requests == 1)
        await lease.release()
        await f.finish()
    }

    /// The remote port is taken on this Mac: the forward falls back to another local port and still reaches the host; the
    /// local holder never sees the forward's traffic.
    @Test func aTakenRemotePortFallsBackAndStillReachesTheHost() async throws {
        let http = try await LoopbackHTTPServer.start { .text("host \($0.path)") }
        defer { http.stop() }
        let holder = try await LoopbackHTTPServer.start { _ in .text("holder") }
        defer { holder.stop() }
        let f = try await Self.fixture(remote: holder.port, target: http.port)
        let lease = try await f.forwards.lease(remotePort: holder.port)
        #expect(lease.localPort != holder.port)
        #expect(!lease.isSamePort)
        #expect(try await Self.fetch(lease.localPort, "/fallback") == "host /fallback")
        #expect(holder.snapshot.requests == 0)
        await lease.release()
        await f.finish()
    }
}
