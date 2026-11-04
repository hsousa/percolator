import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// Percolator and Percolator Dev on one Mac, each forwarding the same remote port (#278): the build defaults keep them
/// apart (Debug: no same-port, fallback 49200-49299), and two same-port registries never collide (the second falls back).
@Suite(.serialized, .timeLimit(.minutes(1))) struct PortForwardsBuildPairTests {
    private static let debugRange: ClosedRange<UInt16> = 49200...49299

    private static func registry(_ settings: PortForwardSettings, _ tunnel: EchoTunnel) -> PortForwards {
        PortForwards(source: { tunnel }, settings: { settings })
    }

    private static func echoes(_ lease: PortForwardLease, _ text: String) async throws {
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data(text.utf8)))
        #expect(await socket.receive(exactly: text.utf8.count) == Data(text.utf8))
        socket.close()
    }

    /// Some port of the Debug fallback range is bindable now; nil = the whole range is taken on this machine.
    private static func debugRangeHasAFreePort() async -> Bool {
        for port in debugRange {
            if let holder = try? await LocalPortHolder(port: port) {
                await holder.close()
                return true
            }
        }
        return false
    }

    @Test func releaseTakesTheRemotePortAndDebugFallsBackIntoItsRange() async throws {
        guard await Self.debugRangeHasAFreePort() else {
            try Test.cancel("every port of the Debug fallback range 49200-49299 is taken on this machine")
        }
        let port = try await LocalPortHolder.freePort()
        let releaseTunnel = EchoTunnel(), debugTunnel = EchoTunnel()
        let release = Self.registry(.defaults(debug: false), releaseTunnel)
        let debug = Self.registry(.defaults(debug: true), debugTunnel)
        // Debug first: it must not take the number Release wants.
        let debugLease = try await debug.lease(remotePort: port)
        let releaseLease = try await release.lease(remotePort: port)
        #expect(releaseLease.localPort == port)
        #expect(releaseLease.isSamePort)
        #expect(Self.debugRange.contains(debugLease.localPort), "Debug got \(debugLease.localPort)")
        try await Self.echoes(releaseLease, "release")
        try await Self.echoes(debugLease, "debug")
        #expect(releaseTunnel.opened == [port])
        #expect(debugTunnel.opened == [port])
        await release.closeAll()
        await debug.closeAll()
    }

    @Test func twoSamePortRegistriesNeverCollideTheSecondFallsBack() async throws {
        let port = try await LocalPortHolder.freePort()
        let firstTunnel = EchoTunnel(), secondTunnel = EchoTunnel()
        let first = Self.registry(.defaults(debug: false), firstTunnel)
        let second = Self.registry(.defaults(debug: false), secondTunnel)
        let a = try await first.lease(remotePort: port)
        let b = try await second.lease(remotePort: port)
        #expect(a.localPort == port)
        #expect(b.localPort != port)
        #expect(b.localPort != 0)
        #expect(!b.isSamePort)
        try await Self.echoes(a, "first")
        try await Self.echoes(b, "second")
        #expect(firstTunnel.opened == [port])
        #expect(secondTunnel.opened == [port])
        await first.closeAll()
        await second.closeAll()
    }
}
