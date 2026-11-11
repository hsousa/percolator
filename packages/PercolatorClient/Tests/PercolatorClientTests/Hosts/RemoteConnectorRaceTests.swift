import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `RemoteConnector` racing its routes (#428): each route starts `routeStagger` after the previous one (or at once when
/// one fails); the first whose key checks out gets the hello, every other is closed without one.
@Suite(.timeLimit(.minutes(1))) struct RemoteConnectorRaceTests {
    private static let a = URL(string: "ws://192.168.1.5:7777")!
    private static let b = URL(string: "wss://studio.example.com/percolator")!
    private static let c = URL(string: "ws://100.64.0.9:7777")!
    private static let stagger = Duration.milliseconds(300)

    private static func welcoming(_ routes: [URL: FakeRemoteDaemon.Route]) -> FakeRemoteDaemon {
        FakeRemoteDaemon(routes: routes) { _ in [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
    }

    private static func connector(
        _ daemon: FakeRemoteDaemon, routes: [URL], pins: PinBox = PinBox(), stagger: Duration, clock: any Clock<Duration> = ManualClock(),
        handshakeTimeout: Duration = .seconds(30), worked: RouteLog = RouteLog(), status: StatusLog = StatusLog(),
        dialer: RemoteConnector.Dialer? = nil
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", routes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, deviceName: "Phone", clientKind: .test,
            handshakeTimeout: handshakeTimeout, routeStagger: stagger, clock: clock,
            dialer: dialer ?? daemon.dialer, routeWorked: worked.callback, status: status.callback
        )
    }

    private static func allClosed(_ daemon: FakeRemoteDaemon) -> Bool {
        daemon.clientEnds.allSatisfy { $0.cancelCount > 0 }
    }

    private static func helloCount(_ daemon: FakeRemoteDaemon) -> Int {
        daemon.dials.indices.reduce(0) { $0 + daemon.hellos($1).count }
    }

    /// A route that never answers its handshake doesn't hold the connect for the handshake timeout: once the stagger
    /// runs out the next route starts and wins; the slow one is closed.
    @Test(.timeLimit(.minutes(1)))
    func aSlowRouteLosesToTheNextOneAfterTheStagger() async throws {
        let daemon = Self.welcoming([Self.a: .silent])
        let clock = ManualClock()
        let worked = RouteLog()
        let status = StatusLog()
        let connector = Self.connector(daemon, routes: [Self.a, Self.b], stagger: Self.stagger, clock: clock, worked: worked, status: status)
        let attempt = Task { try await connector.connect() }
        await clock.waitForSleepers(1)
        #expect(!daemon.dials.contains { $0.url == Self.b }, "the next route waits for the stagger")
        clock.advance(by: Self.stagger)
        let link = try await attempt.value
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(worked.all == [Self.b])
        #expect(status.all == [.connecting, .connected])
        #expect(daemon.hellos(0).isEmpty)
        #expect(daemon.hellos(1).count == 1)
        await link.close()
        await daemon.settle()
        #expect(Self.allClosed(daemon))
    }

    /// Every route racing at once (stagger zero), one of them never dialling through: the other wins with the one
    /// hello, and the hanging one is cancelled.
    @Test(.timeLimit(.minutes(1)))
    func allRoutesRaceAndOnlyTheWinnerSaysHello() async throws {
        let daemon = Self.welcoming([Self.a: .hang])
        let worked = RouteLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], stagger: .zero, worked: worked).connect()
        #expect(worked.all == [Self.b])
        #expect(Set(daemon.dials.map(\.url)) == [Self.a, Self.b])
        #expect(Self.helloCount(daemon) == 1)
        await link.close()
        await daemon.settle()
        #expect(Self.allClosed(daemon))
    }

    /// A key problem on a typed route still wins over routes that are down, whatever order they finish in.
    @Test(.timeLimit(.minutes(1)))
    func aKeyProblemStillWinsWhenRoutesRace() async throws {
        let other = Curve25519.KeyAgreement.PrivateKey()
        let daemon = Self.welcoming([Self.a: .silent, Self.b: .serve(key: other), Self.c: .refuse])
        let pinned = daemon.hostKeyBase64
        let actual = other.publicKey.rawRepresentation.base64EncodedString()
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: actual)) {
            try await Self.connector(
                daemon, routes: [Self.a, Self.b, Self.c], pins: PinBox([pinned]), stagger: .zero, handshakeTimeout: .milliseconds(300), status: status
            ).connect().close()
        }
        #expect(Set(daemon.dials.map(\.url)) == [Self.a, Self.b, Self.c])
        #expect(Self.helloCount(daemon) == 0)
        #expect(status.all == [.connecting, .hostKeyChanged(expected: pinned, actual: actual)])
        await daemon.settle()
        #expect(Self.allClosed(daemon))
    }

    /// Cancelling while several routes are in flight closes all of them.
    @Test(.timeLimit(.minutes(1)))
    func cancellingClosesEveryRouteInFlight() async throws {
        let daemon = Self.welcoming([Self.a: .silent, Self.b: .silent, Self.c: .silent])
        let dialing = AsyncStream.makeStream(of: Void.self)
        let dialer: RemoteConnector.Dialer = { url, headers in
            let transport = try await daemon.dialer(url, headers)
            dialing.continuation.yield()
            return transport
        }
        let connector = Self.connector(daemon, routes: [Self.a, Self.b, Self.c], stagger: .zero, dialer: dialer)
        let attempt = Task { try await connector.connect() }
        var dialed = dialing.stream.makeAsyncIterator()
        for _ in 0..<3 { _ = await dialed.next() }
        attempt.cancel()
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        await daemon.settle()
        #expect(daemon.dials.count == 3)
        #expect(Self.allClosed(daemon))
    }
}
