import CryptoKit
import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Routes the host reported (its welcome, an invitation link) are dialled without header secrets, and a key mismatch
/// on one only makes it unreachable. Also: the advertised input is bounded, and the pairing path reports routes once.
@Suite(.timeLimit(.minutes(1))) struct RemoteConnectorHostOriginTests {
    private static let typed = URL(string: "wss://studio.example.com/percolator")!
    private static let reported = URL(string: "ws://192.168.1.5:7777")!
    private static let pairingID = "p-1"

    private static func otherKey() -> Curve25519.KeyAgreement.PrivateKey { Curve25519.KeyAgreement.PrivateKey() }

    private static func connector(
        _ daemon: FakeRemoteDaemon, routes: [RemoteRoute], pins: PinBox = PinBox(), headers: [String: String] = [:],
        status: StatusLog = StatusLog(), advertised: @escaping @Sendable ([URL], URL) async -> Void = { _, _ in }
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", remoteRoutes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, headers: { headers }, deviceName: "Laptop", clientKind: .test,
            routeStagger: .seconds(30), dialer: daemon.dialer, routesAdvertised: advertised, status: status.callback
        )
    }

    // MARK: Header secrets

    @Test(.timeLimit(.minutes(1)))
    func headerSecretsGoOnlyToTypedRoutes() async throws {
        let daemon = FakeRemoteDaemon(routes: [Self.reported: .refuse]) { _ in [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
        let secret = ["CF-Access-Client-Secret": "s3cret"]
        let routes = [RemoteRoute(url: Self.reported, hostOrigin: true), RemoteRoute(url: Self.typed, hostOrigin: false)]
        try await Self.connector(daemon, routes: routes, headers: secret).connect().close()
        #expect(daemon.dials.map(\.url) == [Self.reported, Self.typed])
        #expect(daemon.dials.map(\.headers) == [[:], secret])
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func theRegistryConnectorDialsHostOriginRoutesWithoutHeaders() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-origin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let secret = ["CF-Access-Client-Secret": "s3cret"]
        let host = try registry.add(name: "Studio", urls: [Self.typed], headers: secret)
        try registry.applyAdvertised(host.id, urls: [Self.reported], carrying: nil)
        let daemon = FakeRemoteDaemon(routes: [Self.typed: .refuse]) { _ in [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
        let connector = RemoteConnector(
            host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test,
            dialer: daemon.dialer
        )
        try await connector.connect().close()
        #expect(daemon.dials.map(\.url) == [Self.typed, Self.reported])
        #expect(daemon.dials.map(\.headers) == [secret, [:]])
    }

    // MARK: Key mismatch

    @Test(.timeLimit(.minutes(1)))
    func anotherKeyOnAHostOriginRouteIsUnreachableNotAChangedKey() async throws {
        let daemon = FakeRemoteDaemon(routes: [Self.reported: .serve(key: Self.otherKey()), Self.typed: .refuse]) { _ in
            [.respond(.welcome(FakeRemoteDaemon.welcome()))]
        }
        let status = StatusLog()
        let routes = [RemoteRoute(url: Self.reported, hostOrigin: true), RemoteRoute(url: Self.typed, hostOrigin: false)]
        let error = await #expect(throws: (any Error).self) {
            try await Self.connector(daemon, routes: routes, pins: PinBox([daemon.hostKeyBase64]), status: status).connect().close()
        }
        #expect(!(error is any PermanentConnectError), "retryable: \(String(describing: error))")
        #expect(status.all == [.connecting])
        #expect(daemon.hellos(0).isEmpty)

        let onlyReported = FakeRemoteDaemon(routes: [Self.reported: .serve(key: Self.otherKey())]) { _ in [] }
        let single = [RemoteRoute(url: Self.reported, hostOrigin: true)]
        await #expect(throws: RemoteConnectError.unexpectedHostKey) {
            try await Self.connector(onlyReported, routes: single, pins: PinBox([onlyReported.hostKeyBase64])).connect().close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherKeyOnATypedRouteIsStillTheKeyProblem() async throws {
        let other = Self.otherKey()
        let daemon = FakeRemoteDaemon(routes: [Self.reported: .refuse, Self.typed: .serve(key: other)]) { _ in [] }
        let pinned = daemon.hostKeyBase64
        let actual = other.publicKey.rawRepresentation.base64EncodedString()
        let status = StatusLog()
        let routes = [RemoteRoute(url: Self.reported, hostOrigin: true), RemoteRoute(url: Self.typed, hostOrigin: false)]
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: actual)) {
            try await Self.connector(daemon, routes: routes, pins: PinBox([pinned]), status: status).connect().close()
        }
        #expect(status.all == [.connecting, .hostKeyChanged(expected: pinned, actual: actual)])
    }

    // MARK: Advertised input

    @Test(.timeLimit(.minutes(1)))
    func onlyABoundedPrefixOfTheWelcomesRoutesIsReported() async throws {
        let many = (1...1000).map { "ws://10.0.\($0 / 250).\($0 % 250 + 1):7777" }
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.welcome(FakeRemoteDaemon.welcome(routes: many)))] }
        let calls = Mutex<[[URL]]>([])
        try await Self.connector(daemon, routes: [RemoteRoute(url: Self.typed, hostOrigin: false)]) { urls, _ in
            calls.withLock { $0.append(urls) }
        }.connect().close()
        let reported = try #require(calls.withLock { $0 }.first)
        #expect(reported.map(\.absoluteString) == Array(many.prefix(HostRegistry.advertisedInputLimit)))
    }

    // MARK: Pairing path

    private struct Reported: Sendable {
        let urls: [URL]
        let carrying: URL
        let pinned: [String]
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodePairingReportsRoutesOnceAfterThePin() async throws {
        let info = PairingInfo(
            id: Self.pairingID, code: FakeRemoteDaemon.ownCode, deviceName: "Laptop",
            expiresAt: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 120).rounded())
        )
        let approved = FakeRemoteDaemon.Action.event(SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: Self.pairingID, outcome: .approved))))
        let daemon = FakeRemoteDaemon { _, hello, _ in
            hello == 0
                ? [.respond(.pairing(info)), approved]
                : [.respond(.welcome(FakeRemoteDaemon.welcome(routes: ["ws://10.0.0.2:7000"])))]
        }
        let pins = PinBox()
        let calls = Mutex<[Reported]>([])
        let connector = Self.connector(daemon, routes: [RemoteRoute(url: Self.typed, hostOrigin: false)], pins: pins) { urls, carrying in
            calls.withLock { $0.append(Reported(urls: urls, carrying: carrying, pinned: pins.written)) }
        }
        try await connector.connect().close()
        #expect(daemon.hellos(0).count == 2)
        let recorded = calls.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded.first?.urls == [URL(string: "ws://10.0.0.2:7000")!])
        #expect(recorded.first?.carrying == Self.typed)
        #expect(recorded.first?.pinned == [daemon.hostKeyBase64], "the first-contact key is pinned before routes are reported")
    }
}
