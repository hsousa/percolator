import CryptoKit
import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `RemoteConnector` over several routes: skipped routes (down, silent, another key), the final errors, ordering and
/// cancellation.
@Suite(.timeLimit(.minutes(1))) struct RemoteConnectorRoutesTests {
    private static let a = URL(string: "ws://192.168.1.5:7777")!
    private static let b = URL(string: "wss://studio.example.com/percolator")!
    private static let c = URL(string: "ws://100.64.0.9:7777")!

    private static func otherKey() -> Curve25519.KeyAgreement.PrivateKey { Curve25519.KeyAgreement.PrivateKey() }

    private static func welcoming(_ routes: [URL: FakeRemoteDaemon.Route]) -> FakeRemoteDaemon {
        FakeRemoteDaemon(routes: routes) { _ in [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
    }

    private static func connector(
        _ daemon: FakeRemoteDaemon, routes: [URL], pins: PinBox = PinBox(), handshakeTimeout: Duration = .seconds(10),
        responseTimeout: Duration = .seconds(10), worked: RouteLog = RouteLog(), status: StatusLog = StatusLog(),
        dialer: RemoteConnector.Dialer? = nil, advertised: AdvertisedLog = AdvertisedLog(), routeStagger: Duration = .seconds(30)
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", routes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, deviceName: "Laptop", clientKind: .test,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, routeStagger: routeStagger,
            dialer: dialer ?? daemon.dialer, routeWorked: worked.callback, routesAdvertised: advertised.callback, status: status.callback
        )
    }

    private static func allClosed(_ daemon: FakeRemoteDaemon) -> Bool {
        daemon.clientEnds.allSatisfy { $0.cancelCount > 0 }
    }

    // MARK: Skipped routes

    @Test(.timeLimit(.minutes(1)))
    func theSecondRouteWorksAfterTheFirstRefusesTheDial() async throws {
        let daemon = Self.welcoming([Self.a: .refuse])
        let worked = RouteLog()
        let status = StatusLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], worked: worked, status: status).connect()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(worked.all == [Self.b])
        #expect(status.all == [.connecting, .connected])
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [FakeRemoteDaemon.Route.hang, .silent])
    func theSecondRouteWorksAfterTheFirstTimesOut(first: FakeRemoteDaemon.Route) async throws {
        let daemon = Self.welcoming([Self.a: first])
        let worked = RouteLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], handshakeTimeout: .milliseconds(200), worked: worked).connect()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(worked.all == [Self.b])
        #expect(daemon.hellos(0).isEmpty)
        await link.close()
        #expect(Self.allClosed(daemon))
    }

    /// A dial that ignores cancellation still loses its route at the deadline; the connection it opens later is closed.
    @Test(.timeLimit(.minutes(1)))
    func aDialIgnoringCancellationIsAbandonedAtTheDeadline() async throws {
        let daemon = Self.welcoming([Self.a: .stuck])
        let worked = RouteLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], handshakeTimeout: .milliseconds(200), worked: worked).connect()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(worked.all == [Self.b])
        await daemon.releaseStuckDials()
        await link.close()
        await daemon.settle()
        #expect(daemon.clientEnds.count == 2)
        #expect(Self.allClosed(daemon), "the abandoned dial's late connection is closed")
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyRouteListIsARetryableError() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let status = StatusLog()
        let error = await #expect(throws: RemoteConnectError.noRoutes) {
            try await Self.connector(daemon, routes: [], status: status).connect().close()
        }
        #expect(!((error as (any Error)?) is any PermanentConnectError))
        #expect(daemon.dials.isEmpty)
        #expect(status.all == [.connecting])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRouteWithAnotherKeyIsSkippedWithoutAHello() async throws {
        let daemon = Self.welcoming([Self.a: .serve(key: Self.otherKey())])
        let pins = PinBox([daemon.hostKeyBase64])
        let worked = RouteLog()
        let status = StatusLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], pins: pins, worked: worked, status: status).connect()
        #expect(daemon.hellos(0).isEmpty, "nothing is sent to a route with another key")
        #expect(daemon.hellos(1).count == 1)
        #expect((daemon.clientEnds.first?.cancelCount ?? 0) > 0, "the skipped route is closed")
        #expect(worked.all == [Self.b])
        #expect(status.all == [.connecting, .connected], "a skipped route is never reported as a changed key")
        #expect(pins.written.isEmpty)
        await link.close()
    }

    // MARK: Exhausted

    @Test(.timeLimit(.minutes(1)))
    func everyRouteWithAnotherKeyIsTheKeyProblem() async throws {
        let first = Self.otherKey()
        let daemon = Self.welcoming([Self.a: .serve(key: first), Self.b: .serve(key: Self.otherKey())])
        let pinned = daemon.hostKeyBase64
        let actual = first.publicKey.rawRepresentation.base64EncodedString()
        let status = StatusLog()
        let worked = RouteLog()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: actual)) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], pins: PinBox([pinned]), worked: worked, status: status).connect().close()
        }
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty && daemon.hellos(1).isEmpty)
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(Self.allClosed(daemon))
        #expect(status.all == [.connecting, .hostKeyChanged(expected: pinned, actual: actual)])
        #expect(worked.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aKeyProblemOnAnyRouteWinsOverRoutesThatAreDown() async throws {
        let other = Self.otherKey()
        let daemon = Self.welcoming([Self.a: .refuse, Self.b: .serve(key: other), Self.c: .hang])
        let pinned = daemon.hostKeyBase64
        let actual = other.publicKey.rawRepresentation.base64EncodedString()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: actual)) {
            try await Self.connector(daemon, routes: [Self.a, Self.b, Self.c], pins: PinBox([pinned]), handshakeTimeout: .milliseconds(200)).connect().close()
        }
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b, Self.c])
    }

    @Test(.timeLimit(.minutes(1)))
    func everyRouteDownIsTheLastErrorAndRetryable() async throws {
        let daemon = Self.welcoming([Self.a: .hang, Self.b: .refuse])
        let status = StatusLog()
        let error = await #expect(throws: URLError.self) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], handshakeTimeout: .milliseconds(200), status: status).connect().close()
        }
        #expect(!((error as (any Error)?) is any PermanentConnectError))
        #expect(status.all == [.connecting])
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
    }

    @Test(.timeLimit(.minutes(1)))
    func everyRouteTimingOutLastIsATimeout() async throws {
        let daemon = Self.welcoming([Self.a: .refuse, Self.b: .hang, Self.c: .silent])
        await #expect(throws: SecureTransportError.handshakeTimeout) {
            try await Self.connector(daemon, routes: [Self.a, Self.b, Self.c], handshakeTimeout: .milliseconds(200)).connect().close()
        }
        await daemon.settle()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b, Self.c])
        #expect(Self.allClosed(daemon))
    }

    // MARK: Final after hello

    @Test(.timeLimit(.minutes(1)))
    func errorsAfterHelloAreNotRetriedOnOtherRoutes() async throws {
        let mismatch = ProtocolError(code: .versionMismatch, message: "v")
        let daemon = FakeRemoteDaemon { _ in [.respond(.failure(mismatch))] }
        let status = StatusLog()
        await #expect(throws: mismatch) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], status: status).connect().close()
        }
        #expect(daemon.dials.map(\.url) == [Self.a])
        #expect(status.all == [.connecting, .versionMismatch])

        let silent = FakeRemoteDaemon { _ in [] }
        await #expect(throws: RemoteConnectError.timedOut) {
            try await Self.connector(silent, routes: [Self.a, Self.b], responseTimeout: .milliseconds(200)).connect().close()
        }
        #expect(silent.dials.map(\.url) == [Self.a])
    }

    // MARK: Order

    @Test(.timeLimit(.minutes(1)))
    func routesAreReadOnEveryConnect() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let routes = Mutex([Self.a, Self.b])
        let worked = RouteLog()
        let connector = RemoteConnector(
            hostID: "h-00000001", routes: { routes.withLock { $0 } }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { nil }, pin: { _ in }, deviceName: "Laptop", clientKind: .test,
            dialer: daemon.dialer, routeWorked: worked.callback
        )
        try await connector.connect().close()
        routes.withLock { $0 = [Self.c, Self.a] }
        try await connector.connect().close()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.c])
        #expect(worked.all == [Self.a, Self.c])
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func theRegistryConnectorTriesTheLastGoodRouteFirstAndRemembersTheWinner() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-routes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", urls: [Self.a, Self.b, Self.c])
        try registry.recordGoodRoute(host.id, url: Self.b)
        let daemon = Self.welcoming([Self.b: .refuse])
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, routeStagger: .seconds(30), dialer: daemon.dialer)

        try await connector.connect().close()
        #expect(daemon.dials.map(\.url) == [Self.b, Self.a], "last good first, then the stored order")
        #expect(registry.host(host.id)?.lastGoodURL == Self.a)
        #expect(registry.host(host.id)?.pinnedHostKey == daemon.hostKeyBase64)

        try await connector.connect().close()
        #expect(daemon.dials.map(\.url).suffix(1) == [Self.a], "the next connect starts from the winner")
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func aRouteTheRegistryCannotRememberStillConnects() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-routes-\(UUID().uuidString)")
        defer {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let daemon = Self.welcoming([Self.a: .refuse])
        let host = try registry.add(name: "Studio", urls: [Self.a, Self.b], pinnedKey: daemon.hostKeyBase64)
        // Saves now fail: remembering the route is best effort.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, routeStagger: .seconds(30), dialer: daemon.dialer)
        try await connector.connect().close()
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b])
        #expect(registry.host(host.id)?.lastGoodURL == nil, "the save failed and was rolled back")
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func aRemovedHostFailsWithoutDialling() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-routes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", urls: [Self.a, Self.b])
        let daemon = FakeRemoteDaemon.welcoming()
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, routeStagger: .seconds(30), dialer: daemon.dialer)
        try registry.remove(host.id)
        await #expect(throws: HostRegistryError.unknownHost) { _ = try await connector.connect() }
        #expect(daemon.dials.isEmpty)
    }

    // MARK: Advertised routes

    private static func advertising(_ routes: [String]?) -> FakeRemoteDaemon {
        FakeRemoteDaemon { _ in [.respond(.welcome(FakeRemoteDaemon.welcome(routes: routes)))] }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeReportsItsParseableRoutesWithTheCarryingRoute() async throws {
        let daemon = Self.advertising(["ws://10.0.0.2:7000", "not a url"])
        let advertised = AdvertisedLog()
        let worked = RouteLog()
        try await Self.connector(daemon, routes: [Self.a], worked: worked, advertised: advertised).connect().close()
        let expected = AdvertisedLog.Call(urls: [URL(string: "ws://10.0.0.2:7000")!], carrying: Self.a)
        #expect(advertised.all == [expected])
        #expect(worked.all == [Self.a])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [nil, [], ["not a url"]] as [[String]?])
    func aWelcomeWithoutUsableRoutesReportsNothing(routes: [String]?) async throws {
        let advertised = AdvertisedLog()
        try await Self.connector(Self.advertising(routes), routes: [Self.a], advertised: advertised).connect().close()
        #expect(advertised.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRouteWithAnotherKeyNeverReportsRoutes() async throws {
        let daemon = Self.advertising(["ws://10.0.0.2:7000"])
        let other = FakeRemoteDaemon(routes: [Self.a: .serve(key: Self.otherKey())]) { _ in [.respond(.welcome(FakeRemoteDaemon.welcome(routes: ["ws://10.0.0.9:7000"])))] }
        let advertised = AdvertisedLog()
        await #expect(throws: RemoteTrustError.self) {
            try await Self.connector(other, routes: [Self.a], pins: PinBox([daemon.hostKeyBase64]), advertised: advertised).connect().close()
        }
        #expect(advertised.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedHelloNeverReportsRoutes() async throws {
        let mismatch = ProtocolError(code: .versionMismatch, message: "v")
        let daemon = FakeRemoteDaemon { _ in [.respond(.failure(mismatch))] }
        let advertised = AdvertisedLog()
        await #expect(throws: mismatch) {
            try await Self.connector(daemon, routes: [Self.a], advertised: advertised).connect().close()
        }
        #expect(advertised.all.isEmpty)
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func theRegistryConnectorMergesAdvertisedRoutesIdempotently() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-routes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", urls: [Self.a])
        let daemon = Self.advertising(["ws://10.0.0.2:7000", "ws://127.0.0.1:7000"])
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, routeStagger: .seconds(30), dialer: daemon.dialer)
        let expected = [Self.a, URL(string: "ws://10.0.0.2:7000")!]

        try await connector.connect().close()
        #expect(registry.host(host.id)?.urls == expected)
        #expect(registry.host(host.id)?.advertisedURLs == [expected[1]])
        try await connector.connect().close()
        #expect(registry.host(host.id)?.urls == expected)
        #expect(registry.host(host.id)?.advertisedURLs == [expected[1]])
    }

    // MARK: Cancellation

    @Test(.timeLimit(.minutes(1)), arguments: [FakeRemoteDaemon.Route.hang, .silent, .stuck])
    func cancellingMidRoutesStopsAndClosesEverything(first: FakeRemoteDaemon.Route) async throws {
        let daemon = Self.welcoming([Self.a: first])
        let dialing = AsyncStream.makeStream(of: Void.self)
        let dialer: RemoteConnector.Dialer = { url, headers in
            dialing.continuation.yield()
            return try await daemon.dialer(url, headers)
        }
        let connector = Self.connector(daemon, routes: [Self.a, Self.b], handshakeTimeout: TestTiming.beyondTheTimeLimit, dialer: dialer)
        let attempt = Task { try await connector.connect() }
        var iterator = dialing.stream.makeAsyncIterator()
        _ = await iterator.next()
        try await Task.sleep(for: .milliseconds(50))
        let cancelled = ContinuousClock.now
        attempt.cancel()
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        #expect(ContinuousClock.now - cancelled < TestTiming.prompt, "cancelling never waits for the dial")
        await daemon.releaseStuckDials()
        await daemon.settle()
        #expect(daemon.dials.map(\.url) == [Self.a], "no other route is tried")
        #expect(Self.allClosed(daemon))
    }
}
