import Foundation
import Testing
@testable import PercolatorClient

/// A forward whose start fails (its last try, or `stop()` mid-start) is stopped before `start` throws: no listener,
/// no bound port, no accepted connection outlives it, and the error is always `listenerFailed` (#278).
@Suite(.timeLimit(.minutes(1))) struct ForwardListenerStartFailureTests {
    private static let samePort = ForwardBinding(sameLocalPort: true, fallback: nil)

    /// One candidate (P, no any-port tries): once v4 is ready a connection is accepted and served, then a BSD server
    /// takes `[::1]:P` (probed: it may while only the v4 listener holds P; an earlier `::1` holder would fail v4
    /// instead), so `::1` fails and the start fails. The connection is closed and P is free on both families once
    /// `start` threw.
    @Test func aFailedLastTryLeavesNoListenerAndClosesItsConnections() async throws {
        let port = try await LocalPortHolder.freePort()
        let accepted = Locked<LocalSocket?>(nil)
        let holder = Locked<BSDListener?>(nil)
        let seams = ForwardListener.Seams(anyPortAttempts: 0) { _, bound in
            guard let socket = try? await LocalSocket(port: bound, host: "127.0.0.1") else { return }
            #expect(await socket.send(Data("ping".utf8)))
            #expect(await socket.receive(exactly: 4) == Data("ping".utf8))
            accepted.withLock { $0 = socket }
            holder.withLock { $0 = try? BSDListener(port: bound, address: .loopback6) }
        }
        await #expect(throws: PortForwardError.listenerFailed) {
            _ = try await ForwardListener.start(
                remotePort: port, binding: Self.samePort, seams: seams, source: { EchoTunnel() })
        }
        let held = try #require(holder.withLock { $0 }, "::1 holder did not bind")
        held.close()
        let socket = try #require(accepted.withLock { $0 }, "v4 never accepted: the window was not exercised")
        #expect(await socket.receive() == nil)
        socket.close()
        // The cancelled connection may leave P in TIME_WAIT: rebind as a dev server does (SO_REUSEADDR).
        try BSDListener(port: port, address: .loopback4, reuse: .reuseAddress).close()
        try BSDListener(port: port, address: .loopback6, reuse: .reuseAddress).close()
    }

    /// `stop()` while starting (here: between the v4 and `::1` binds, on a try that is not the last and on the last)
    /// fails the start with `listenerFailed`, not `CancellationError`, and frees the v4 listener's port.
    @Test(arguments: [0, ForwardListener.anyPortAttempts])
    func stopDuringStartFailsWithListenerFailed(anyPortAttempts: Int) async throws {
        let port = try await LocalPortHolder.freePort()
        let seams = ForwardListener.Seams(anyPortAttempts: anyPortAttempts) { forward, _ in forward.stop() }
        await #expect(throws: PortForwardError.listenerFailed) {
            _ = try await ForwardListener.start(
                remotePort: port, binding: Self.samePort, seams: seams, source: { EchoTunnel() })
        }
        try BSDListener(port: port, address: .loopback4).close()
        try BSDListener(port: port, address: .loopback6).close()
    }
}
