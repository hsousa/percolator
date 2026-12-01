import CryptoKit
import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct RemoteConnectorTests {
    private static let url = URL(string: "wss://studio.example.com/percolator")!
    private static let pairingID = "pair-1"

    private static func info(expiresIn seconds: TimeInterval = 120) -> PairingInfo {
        // Whole seconds: the wire's ISO 8601 dates drop fractions, and the tests compare what the connector reports.
        PairingInfo(id: pairingID, code: FakeRemoteDaemon.ownCode, deviceName: "Laptop", expiresAt: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + seconds).rounded()))
    }

    private static func result(_ outcome: PairingOutcome) -> FakeRemoteDaemon.Action {
        .event(SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: pairingID, outcome: outcome))))
    }

    private static func failure(_ code: ProtocolError.Code) -> FakeRemoteDaemon.Action {
        .respond(.failure(ProtocolError(code: code, message: code.rawValue)))
    }

    private static func connector(
        _ daemon: FakeRemoteDaemon, pins: PinBox = PinBox(), identity: DeviceIdentity = DeviceIdentity(secrets: InMemorySecretStore()),
        headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(10), pairingGrace: Duration = .seconds(10),
        pairingTimeout: Duration = .seconds(120), status: StatusLog = StatusLog(),
        onStatus: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) -> RemoteConnector {
        let log = status.callback
        return RemoteConnector(
            hostID: "h-00000001", url: url, identity: identity,
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, headers: headers,
            deviceName: "Laptop", clientKind: .test,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, pairingGrace: pairingGrace, pairingTimeout: pairingTimeout,
            dialer: daemon.dialer, status: { log($0); onStatus($0) }
        )
    }

    /// The attempt task, for a status callback that cancels the attempt it is part of.
    private final class AttemptBox: Sendable {
        private let task = Mutex<Task<any DaemonLink, any Error>?>(nil)
        func set(_ attempt: Task<any DaemonLink, any Error>) { task.withLock { $0 = attempt } }
        func cancel() { task.withLock { $0 }?.cancel() }
    }

    /// Every connection the connector dialled has been closed from the client end.
    private static func allClosed(_ daemon: FakeRemoteDaemon) -> Bool {
        daemon.clientEnds.allSatisfy { $0.cancelCount > 0 }
    }

    // MARK: Host key

    @Test(.timeLimit(.minutes(1)))
    func firstConnectPinsTheHostKeyAndSecondConnectMatchesIt() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let pins = PinBox()
        let connector = Self.connector(daemon, pins: pins)
        let first = try await connector.connect()
        #expect(pins.written == [daemon.hostKeyBase64])
        #expect(first.welcome == FakeRemoteDaemon.welcome())
        await first.close()
        let second = try await connector.connect()
        #expect(pins.written == [daemon.hostKeyBase64], "an existing pin is never written again")
        await second.close()
        #expect(daemon.dials.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangedHostKeyFailsBeforeHelloAndClosesTheConnection() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let pinned = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let pins = PinBox([pinned])
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: daemon.hostKeyBase64)) {
            try await Self.connector(daemon, pins: pins, status: status).connect().close()
        }
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty)
        #expect(pins.written.isEmpty)
        #expect(Self.allClosed(daemon))
        #expect(status.all == [.connecting, .hostKeyChanged(expected: pinned, actual: daemon.hostKeyBase64)])
    }

    @Test(.timeLimit(.minutes(1)))
    func trustFailuresArePermanentAndRetryableErrorsAreNot() {
        // As `DaemonStore` sees them: an `any Error` from `connect()`.
        let permanent: [any Error] = [RemoteTrustError.hostKeyMismatch(expected: "a", actual: "b"), RemoteTrustError.pairingDenied, RemoteTrustError.pairingExpired,
                                      RemoteTrustError.pairingCodeMismatch]
        let retryable: [any Error] = [RemoteConnectError.pairingBusy, RemoteConnectError.pairingPaused, RemoteConnectError.notPaired,
                                      RemoteConnectError.unexpectedResponse, RemoteConnectError.timedOut]
        #expect(permanent.allSatisfy { $0 is any PermanentConnectError })
        #expect(retryable.allSatisfy { !($0 is any PermanentConnectError) })
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func reTrustingThroughTheRegistryLetsTheNextConnectThrough() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-connector-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", url: Self.url, headers: ["CF-Access-Client-Id": "abc"])
        let identity = DeviceIdentity(secrets: secrets)
        let original = FakeRemoteDaemon.welcoming()
        let replaced = FakeRemoteDaemon.welcoming()

        let first = RemoteConnector(host: host.id, registry: registry, identity: identity, deviceName: "Laptop", clientKind: .test, dialer: original.dialer)
        try await first.connect().close()
        #expect(registry.host(host.id)?.pinnedHostKey == original.hostKeyBase64)
        #expect(original.dials.first?.headers == ["CF-Access-Client-Id": "abc"])
        #expect(original.dials.first?.url == Self.url)

        let moved = RemoteConnector(host: host.id, registry: registry, identity: identity, deviceName: "Laptop", clientKind: .test, dialer: replaced.dialer)
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: original.hostKeyBase64, actual: replaced.hostKeyBase64)) {
            try await moved.connect().close()
        }
        #expect(registry.host(host.id)?.pinnedHostKey == original.hostKeyBase64, "a mismatch never re-pins")

        try registry.trust(host.id, newKey: replaced.hostKeyBase64)
        try await moved.connect().close()
    }

    /// A secret store recording, per account read, whether the read ran on the main thread.
    private final class ThreadRecordingSecrets: SecretStore {
        let inner = InMemorySecretStore()
        private let reads = Mutex<[(account: String, onMain: Bool)]>([])
        func readsOnMain(_ account: String) -> [Bool] { reads.withLock { $0.filter { $0.account == account }.map(\.onMain) } }
        func get(_ account: String) throws -> Data? {
            reads.withLock { $0.append((account, Thread.isMainThread)) }
            return try inner.get(account)
        }
        func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
        func setIfAbsent(_ data: Data, for account: String) throws -> Bool { try inner.setIfAbsent(data, for: account) }
        func delete(_ account: String) throws { try inner.delete(account) }
    }

    /// #651: every (re)connect reads the header secrets; the keychain read never runs on the main thread.
    @MainActor @Test(.timeLimit(.minutes(1)))
    func headerSecretsAreReadOffTheMainThread() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-connector-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = ThreadRecordingSecrets()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", url: Self.url, headers: ["CF-Access-Client-Id": "abc"])
        let daemon = FakeRemoteDaemon.welcoming()
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, dialer: daemon.dialer)
        try await connector.connect().close()
        try await connector.connect().close()
        #expect(daemon.dials.map(\.headers) == [["CF-Access-Client-Id": "abc"], ["CF-Access-Client-Id": "abc"]])
        #expect(secrets.readsOnMain("headers.\(host.id)") == [false, false])
        #expect(!secrets.readsOnMain("device-key").contains(true))
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func readHeadersMatchesTheSynchronousRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-connector-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let withHeaders = try registry.add(name: "A", url: Self.url, headers: ["k": "v"])
        let without = try registry.add(name: "B", url: URL(string: "wss://b.example.com")!)
        #expect(try await registry.readHeaders(for: withHeaders.id) == ["k": "v"])
        #expect(try await registry.readHeaders(for: without.id).isEmpty)
        await #expect(throws: HostRegistryError.unknownHost) { _ = try await registry.readHeaders(for: "h-ffffffff") }
        try secrets.delete("headers.\(withHeaders.id)")
        await #expect(throws: HostRegistryError.missingSecret) { _ = try await registry.readHeaders(for: withHeaders.id) }
        try secrets.set(Data("nope".utf8), for: "headers.\(withHeaders.id)")
        await #expect(throws: DecodingError.self) { _ = try await registry.readHeaders(for: withHeaders.id) }
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func aRemovedHostFailsWithoutDialling() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-connector-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        let host = try registry.add(name: "Studio", url: Self.url)
        let daemon = FakeRemoteDaemon.welcoming()
        let connector = RemoteConnector(host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test, dialer: daemon.dialer)
        try registry.remove(host.id)
        await #expect(throws: HostRegistryError.unknownHost) { _ = try await connector.connect() }
        #expect(daemon.dials.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConcurrentPinOfTheSameKeyIsFine() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        // Unpinned when checked; by the time the pin is written someone else pinned the same key.
        let pins = PinBox([nil, daemon.hostKeyBase64], failure: HostRegistryError.alreadyPinned)
        try await Self.connector(daemon, pins: pins).connect().close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aConcurrentPinOfAnotherKeyIsAMismatch() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let other = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        // Unpinned before dialling and at the handshake; pinned by someone else by the time the welcome arrives.
        let pins = PinBox([nil, nil, other], failure: HostRegistryError.alreadyPinned)
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: other, actual: daemon.hostKeyBase64)) {
            try await Self.connector(daemon, pins: pins).connect().close()
        }
        await daemon.settle()
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aPinThatCannotBeStoredFailsTheConnect() async throws {
        // A first-contact key is pinned only after the host answers hello (a welcome here), so the hello goes out.
        let daemon = FakeRemoteDaemon.welcoming()
        let pins = PinBox([nil], failure: HostRegistryError.readOnly)
        await #expect(throws: HostRegistryError.readOnly) { _ = try await Self.connector(daemon, pins: pins).connect() }
        await daemon.settle()
        #expect(daemon.hellos(0).count == 1)
        #expect(Self.allClosed(daemon))
    }

    // MARK: Hello

    @Test(.timeLimit(.minutes(1)))
    func aKnownDeviceIsWelcomedWithARemoteHello() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in
            [.respond(.welcome(FakeRemoteDaemon.welcome(seq: 4))), .event(SequencedEvent(seq: 5, event: .accountsUpdated([])))]
        }
        let secrets = InMemorySecretStore()
        let identity = DeviceIdentity(secrets: secrets)
        let status = StatusLog()
        let link = try await Self.connector(daemon, identity: identity, status: status).connect()
        #expect(link.welcome.seq == 4)
        var events = link.events.makeAsyncIterator()
        #expect(await events.next() == SequencedEvent(seq: 5, event: .accountsUpdated([])))
        #expect(daemon.hellos(0) == [Hello(
            protocolVersion: ProtocolVersion.current, clientKind: .test, transport: "remote", deviceName: "Laptop", minimumPeer: ProtocolVersion.minimumPeer)])
        #expect(daemon.deviceKey(0) == (try await identity.privateKey()).publicKey.rawRepresentation, "the handshake uses the device key")
        #expect(status.all == [.connecting, .connected])
        await link.close()
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func headersFromTheProviderReachTheDialer() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let headers = ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"]
        try await Self.connector(daemon, headers: { headers }).connect().close()
        #expect(daemon.dials.map(\.headers) == [headers])
        #expect(daemon.dials.map(\.url) == [Self.url])
    }

    @Test(.timeLimit(.minutes(1)))
    func aHeaderProviderFailureFailsWithoutDialling() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        await #expect(throws: HostRegistryError.missingSecret) {
            try await Self.connector(daemon, headers: { throw HostRegistryError.missingSecret }).connect().close()
        }
        #expect(daemon.dials.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDialFailurePassesThrough() async throws {
        let status = StatusLog()
        let connector = RemoteConnector(
            hostID: "h-00000001", url: Self.url, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { nil }, pin: { _ in }, deviceName: "Laptop", clientKind: .test,
            dialer: { _, _ in throw URLError(.cannotConnectToHost) }, status: status.callback
        )
        await #expect(throws: URLError.self) { _ = try await connector.connect() }
        #expect(status.all == [.connecting])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSilentHandshakeTimesOutAndCloses() async throws {
        let daemon = FakeRemoteDaemon(handshakes: false) { _, _, _ in [] }
        await #expect(throws: SecureTransportError.handshakeTimeout) {
            try await Self.connector(daemon, handshakeTimeout: .milliseconds(200)).connect().close()
        }
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredHelloTimesOutAndCloses() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [] }
        await #expect(throws: RemoteConnectError.timedOut) {
            try await Self.connector(daemon, responseTimeout: .milliseconds(200)).connect().close()
        }
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func versionMismatchPassesThroughAsTheProtocolError() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [Self.failure(.versionMismatch)] }
        let status = StatusLog()
        await #expect(throws: ProtocolError(code: .versionMismatch, message: "versionMismatch")) {
            try await Self.connector(daemon, status: status).connect().close()
        }
        #expect(status.all == [.connecting, .versionMismatch])
        #expect(Self.allClosed(daemon))
    }

    /// ADR 0036: the refusal's floor names the side to update. A host whose floor is above this app: `.appOutdated`;
    /// a host older than this app's floor: `.versionMismatch` (update the host).
    @Test(.timeLimit(.minutes(1)))
    func versionMismatchNamesTheOutdatedSide() async throws {
        let newer = VersionMismatch(daemonVersion: "9", protocolVersion: ProtocolVersion.current + 5, minimumPeer: ProtocolVersion.current + 1)
        let older = VersionMismatch(daemonVersion: "1", protocolVersion: ProtocolVersion.minimumPeer - 1, minimumPeer: ProtocolVersion.minimumPeer - 1)
        for (mismatch, expected) in [(newer, RemoteHostStatus.appOutdated), (older, .versionMismatch)] {
            let refusal = ProtocolError(code: .versionMismatch, message: "m", mismatch: mismatch)
            let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.failure(refusal))] }
            let status = StatusLog()
            await #expect(throws: refusal) { try await Self.connector(daemon, status: status).connect().close() }
            #expect(status.all == [.connecting, expected])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func pairingBusyAndNotPairedMapToTypedErrors() async throws {
        for (code, expected) in [(ProtocolError.Code.pairingBusy, RemoteConnectError.pairingBusy), (.notPaired, .notPaired), (.pairingPaused, .pairingPaused)] {
            let daemon = FakeRemoteDaemon { _, _, _ in [Self.failure(code), .close] }
            await #expect(throws: expected) { _ = try await Self.connector(daemon).connect() }
            #expect(Self.allClosed(daemon))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func otherFailuresPassThrough() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [Self.failure(.internalError)] }
        await #expect(throws: ProtocolError(code: .internalError, message: "internalError")) {
            try await Self.connector(daemon).connect().close()
        }
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnexpectedAnswerToHelloFails() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.accepted)] }
        await #expect(throws: RemoteConnectError.unexpectedResponse) { _ = try await Self.connector(daemon).connect() }
        #expect(Self.allClosed(daemon))
    }

    // MARK: Pairing

    @Test(.timeLimit(.minutes(1)))
    func approvedPairingSaysHelloAgainAndTheResultNeverReachesTheLink() async throws {
        let info = Self.info()
        let daemon = FakeRemoteDaemon { _, hello, _ in
            hello == 0
                ? [.respond(.pairing(info)), Self.result(.approved)]
                : [.respond(.welcome(FakeRemoteDaemon.welcome(seq: 7))), .event(SequencedEvent(seq: 8, event: .accountsUpdated([])))]
        }
        let status = StatusLog()
        let link = try await Self.connector(daemon, status: status).connect()
        #expect(status.all == [.connecting, .awaitingPairing(daemon.shown(info)), .connected])
        #expect(daemon.dials.count == 1, "pairing completes on the same connection")
        #expect(daemon.hellos(0).count == 2)
        #expect(daemon.hellos(0).allSatisfy { $0.transport == "remote" && $0.deviceName == "Laptop" })
        var events = link.events.makeAsyncIterator()
        #expect(await events.next()?.seq == 8, "the seq-0 pairing result is consumed by the connector")
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func deniedPairingIsPermanent() async throws {
        let info = Self.info()
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(info)), Self.result(.denied), .close] }
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.pairingDenied) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(status.all == [.connecting, .awaitingPairing(daemon.shown(info)), .pairingDenied])
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["12345", "1234567", "12345a", "12 456", "١٢٣٤٥٦", ""])
    func aPairingCodeThatIsNotSixASCIIDigitsIsRefused(code: String) async throws {
        var odd = Self.info()
        odd.code = code
        let info = odd
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(info))] }
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.unexpectedResponse) { _ = try await Self.connector(daemon, status: status).connect() }
        // Never shown to the person.
        #expect(!status.all.contains { if case .awaitingPairing = $0 { true } else { false } })
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodeShownIsDerivedFromThisEndsHandshake() async throws {
        let info = Self.info()
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(info))] }
        let status = StatusLog()
        let attempt = Task { try await Self.connector(daemon, status: status).connect() }
        defer { attempt.cancel() }
        await status.waitFor { if case .awaitingPairing = $0 { true } else { false } }
        let shown = try #require(status.all.compactMap { if case .awaitingPairing(let info) = $0 { info } else { nil } }.first)
        let code = try #require(daemon.code(0))
        #expect(shown.code == code)
        #expect(shown == daemon.shown(info), "everything but the code is the host's")
    }

    @Test(.timeLimit(.minutes(1)))
    func aHostReportingAnotherCodeFailsWithoutAskingForApproval() async throws {
        // What a man in the middle relaying the host's answer looks like: the host's code is from its own handshake.
        var other = Self.info()
        other.code = FakeRemoteDaemon.otherCode
        let info = other
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(info)), Self.result(.approved)] }
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.pairingCodeMismatch) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(status.all == [.connecting, .pairingCodeMismatch])
        #expect(daemon.hellos(0).count == 1, "never waits for the approval nor says hello again")
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodeMismatchOnFirstContactPinsNothing() async throws {
        // Connection 0 goes through a man in the middle (the host's code is another handshake's); connection 1 reaches
        // the real host, which pairs as usual.
        var other = Self.info()
        other.code = FakeRemoteDaemon.otherCode
        let (relayed, info) = (other, Self.info())
        let daemon = FakeRemoteDaemon { connection, hello, _ in
            switch (connection, hello) {
            case (0, _): [.respond(.pairing(relayed))]
            case (_, 0): [.respond(.pairing(info)), Self.result(.approved)]
            default: [.respond(.welcome(FakeRemoteDaemon.welcome()))]
            }
        }
        let pins = PinBox()
        let status = StatusLog()
        let connector = Self.connector(daemon, pins: pins, status: status)
        await #expect(throws: RemoteTrustError.pairingCodeMismatch) { _ = try await connector.connect() }
        #expect(pins.written.isEmpty)
        let link = try await connector.connect()
        #expect(pins.written == [daemon.hostKeyBase64])
        #expect(!status.all.contains { if case .hostKeyChanged = $0 { true } else { false } })
        #expect(status.all.suffix(3) == [.connecting, .awaitingPairing(daemon.shown(info, connection: 1)), .connected])
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMatchingCodeOnFirstContactPinsBeforeTheApproval() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info()))] }
        let pins = PinBox()
        let status = StatusLog()
        let attempt = Task { try await Self.connector(daemon, pins: pins, status: status).connect() }
        defer { attempt.cancel() }
        await status.waitFor { if case .awaitingPairing = $0 { true } else { false } }
        #expect(pins.written == [daemon.hostKeyBase64])
    }

    @Test(.timeLimit(.minutes(1)))
    func expiredPairingIsPermanent() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info())), Self.result(.expired), .close] }
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.pairingExpired) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(status.all.last == .pairingExpired)
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aPairingThatOutlivesItsExpiryTimesOut() async throws {
        // Already expired by the host's clock, and the host never says so: the grace bounds the wait.
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info(expiresIn: -1)))] }
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.pairingExpired) {
            try await Self.connector(daemon, pairingGrace: .milliseconds(200), status: status).connect().close()
        }
        #expect(status.all.last == .pairingExpired)
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aResultForAnotherPairingIsIgnored() async throws {
        let info = Self.info()
        let daemon = FakeRemoteDaemon { _, hello, _ in
            hello == 0
                ? [.respond(.pairing(info)), .event(SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: "other", outcome: .denied)))), Self.result(.approved)]
                : [.respond(.welcome(FakeRemoteDaemon.welcome()))]
        }
        try await Self.connector(daemon).connect().close()
    }

    @Test(.timeLimit(.minutes(1)))
    func approvedButAskedToPairAgainFails() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info())), Self.result(.approved)] }
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.unexpectedResponse) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(daemon.hellos(0).count == 2)
        #expect(Self.allClosed(daemon))
        #expect(status.all.last == .connecting, "the pairing code is no longer shown")
    }

    @Test(.timeLimit(.minutes(1)))
    func approvedButClosedBeforeTheSecondHelloFails() async throws {
        let daemon = FakeRemoteDaemon { _, hello, _ in
            hello == 0 ? [.respond(.pairing(Self.info())), Self.result(.approved)] : [.close]
        }
        let status = StatusLog()
        await #expect(throws: ClientError.connectionClosed) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(Self.allClosed(daemon))
        #expect(status.all.last == .connecting)
    }

    @Test(.timeLimit(.minutes(1)))
    func approvedButTheSecondHelloIsNeverAnsweredTimesOut() async throws {
        let daemon = FakeRemoteDaemon { _, hello, _ in
            hello == 0 ? [.respond(.pairing(Self.info())), Self.result(.approved)] : []
        }
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.timedOut) {
            try await Self.connector(daemon, responseTimeout: .milliseconds(200), status: status).connect().close()
        }
        #expect(daemon.hellos(0).count == 2)
        #expect(Self.allClosed(daemon))
        #expect(status.all.last == .connecting)
    }

    @Test(.timeLimit(.minutes(1)))
    func theConnectionClosingWhilePendingFails() async throws {
        let info = Self.info()
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(info)), .close] }
        let status = StatusLog()
        await #expect(throws: ClientError.connectionClosed) { _ = try await Self.connector(daemon, status: status).connect() }
        #expect(Self.allClosed(daemon))
        #expect(status.all == [.connecting, .awaitingPairing(daemon.shown(info)), .connecting])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFarFutureExpiryNeverExtendsThePairingTimeout() async throws {
        // The host's expiry is not trusted to lengthen the wait: the client's own pairing timeout bounds it.
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info(expiresIn: 365 * 24 * 3600)))] }
        let status = StatusLog()
        await #expect(throws: RemoteTrustError.pairingExpired) {
            try await Self.connector(daemon, pairingGrace: .milliseconds(100), pairingTimeout: .milliseconds(100), status: status).connect().close()
        }
        #expect(status.all.last == .pairingExpired)
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingAsTheHostKeyMismatchIsReportedStillThrowsTheMismatch() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let pinned = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let box = AttemptBox()
        let connector = Self.connector(daemon, pins: PinBox([pinned]), onStatus: { status in
            if case .hostKeyChanged = status { box.cancel() }
        })
        let (start, starter) = AsyncStream.makeStream(of: Void.self)
        let attempt = Task<any DaemonLink, any Error> {
            for await _ in start { break }
            return try await connector.connect()
        }
        box.set(attempt)
        starter.yield()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: daemon.hostKeyBase64)) {
            _ = try await attempt.value
        }
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingOnceConnectedNeverReturnsADeadLink() async throws {
        let daemon = FakeRemoteDaemon.welcoming()
        let box = AttemptBox()
        let connector = Self.connector(daemon, onStatus: { status in
            if status == .connected { box.cancel() }
        })
        let (start, starter) = AsyncStream.makeStream(of: Void.self)
        let attempt = Task<any DaemonLink, any Error> {
            for await _ in start { break }
            return try await connector.connect()
        }
        box.set(attempt)
        starter.yield()
        let link = try #require(try await attempt.value as? DaemonClientLink)
        #expect(await !link.client.isClosed)
        #expect(daemon.clientEnds.allSatisfy { $0.cancelCount == 0 })
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingWhilePairingClosesTheConnection() async throws {
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.pairing(Self.info()))] }
        let status = StatusLog()
        let connector = Self.connector(daemon, status: status)
        let attempt = Task { try await connector.connect() }
        await status.waitFor { if case .awaitingPairing = $0 { true } else { false } }
        attempt.cancel()
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        await daemon.settle()
        #expect(Self.allClosed(daemon))
        #expect(status.all.last == .connecting, "the pairing code is no longer shown")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingBeforeTheDialReturnsClosesWhatItReturns() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        defer { serverEnd.cancel() }
        let dialing = AsyncStream.makeStream(of: Void.self)
        let connector = RemoteConnector(
            hostID: "h-00000001", url: Self.url, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { nil }, pin: { _ in }, deviceName: "Laptop", clientKind: .test,
            dialer: { _, _ in
                dialing.continuation.yield()
                // A dial that ignores cancellation and still hands back a transport.
                try? await Task.sleep(for: .milliseconds(200))
                return clientEnd
            }
        )
        let attempt = Task { try await connector.connect() }
        var iterator = dialing.stream.makeAsyncIterator()
        _ = await iterator.next()
        attempt.cancel()
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        // The abandoned dial hands its transport back later (200 ms): it is closed then, not when the attempt throws.
        #expect(await waitFor { clientEnd.cancelCount > 0 })
    }
}
