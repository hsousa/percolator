import CryptoKit
import Foundation
import Synchronization
import PercolatorProtocol

/// Where a remote host's connection attempt stands, for the UI to word. Reported by `RemoteConnector`.
public enum RemoteHostStatus: Equatable, Sendable {
    case connecting
    /// The host doesn't know this device: the person approves `info.code` on the host's Mac.
    case awaitingPairing(PairingInfo)
    case connected
    /// The host's key isn't the pinned one (base64 keys). No hello is sent until the person re-trusts it.
    case hostKeyChanged(expected: String, actual: String)
    case pairingDenied
    case pairingExpired
    /// The host's pairing code isn't the one this device derived from its own handshake: someone may be in the middle.
    case pairingCodeMismatch
    /// Spare: the host refused this device outright.
    case notAuthorized
    /// The host runs another protocol version (only an update on that host fixes it).
    case versionMismatch
}

/// A connect failure retrying can't fix: the person has to act first (re-trust a host key, ask for pairing again).
/// `DaemonStore` stops reconnecting on one.
public protocol PermanentConnectError: Error, Sendable {}

/// Connect failures the person must resolve before another attempt.
public enum RemoteTrustError: PermanentConnectError, Equatable {
    /// The host's static key (base64) isn't the pinned one: maybe another machine, maybe a reinstalled daemon.
    case hostKeyMismatch(expected: String, actual: String)
    /// The person on the host's Mac denied pairing.
    case pairingDenied
    /// Nobody approved in time (or the host said it expired). Permanent so an unattended host isn't prompted again
    /// every couple of minutes (each prompt holding its one pending slot): the person retries.
    case pairingExpired
    /// The host's pairing code (well-formed) isn't the one this device derived from its own handshake hash: each end
    /// is in a different handshake, so someone may be in the middle. Nothing is pinned. Permanent so this device
    /// doesn't retry itself into more guesses for a relay every backoff (a hostile relay can still make its own).
    case pairingCodeMismatch
}

/// Connect failures a later attempt may get past.
public enum RemoteConnectError: Error, Equatable, Sendable {
    /// Another device is pairing with the host right now.
    case pairingBusy
    case notPaired
    /// The host answered hello with something that isn't a welcome, a pairing or a failure.
    case unexpectedResponse
    /// The host didn't answer hello in time.
    case timedOut
}

/// Connects to one remote host: WebSocket (`dialer`), Noise with this device's key, host-key pinning, then hello
/// (with pairing when the host doesn't know the device yet).
public struct RemoteConnector: DaemonConnecting {
    public typealias Dialer = @Sendable (URL, [String: String]) async throws -> any FrameTransport

    /// The daemon's pairing timeout: a host-supplied `expiresAt` never makes the client wait longer.
    public static let pairingTimeout: Duration = .seconds(120)

    public let hostID: String
    public let url: URL
    private let identity: DeviceIdentity
    private let pinnedKey: @Sendable () async throws -> String?
    private let pin: @Sendable (String) async throws -> Void
    private let headers: @Sendable () async throws -> [String: String]
    private let deviceName: String
    private let clientKind: ClientKind
    private let handshakeTimeout: Duration
    private let responseTimeout: Duration
    private let pairingGrace: Duration
    private let pairingTimeout: Duration
    private let dialer: Dialer
    private let status: @Sendable (RemoteHostStatus) -> Void

    /// - Parameters:
    ///   - pinnedKey: the host's pinned key (base64), read on every connect.
    ///   - pin: stores the key of a host seen for the first time.
    ///   - handshakeTimeout: bounds the Noise handshake.
    ///   - responseTimeout: bounds each wait for an answer to hello.
    ///   - pairingGrace: how long past the pairing's `expiresAt` the result is still awaited (clock skew, latency).
    ///   - pairingTimeout: the longest a pairing is awaited (before `pairingGrace`) whatever `expiresAt` the host sends.
    public init(
        hostID: String, url: URL, identity: DeviceIdentity,
        pinnedKey: @escaping @Sendable () async throws -> String?, pin: @escaping @Sendable (String) async throws -> Void,
        headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
        deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        self.hostID = hostID
        self.url = url
        self.identity = identity
        self.pinnedKey = pinnedKey
        self.pin = pin
        self.headers = headers
        self.deviceName = deviceName
        self.clientKind = clientKind
        self.handshakeTimeout = handshakeTimeout
        self.responseTimeout = responseTimeout
        self.pairingGrace = pairingGrace
        self.pairingTimeout = pairingTimeout
        self.dialer = dialer
        self.status = status
    }

    /// Reads the pin and header secrets from `registry` on each connect (so a re-trust applies to the next attempt).
    /// The URL is the host's at creation: make a new connector when it changes. A host removed from the registry
    /// fails with `HostRegistryError.unknownHost`.
    @MainActor
    public init(
        host id: String, registry: HostRegistry, identity: DeviceIdentity, deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        // An unknown id still makes a connector (its connects fail), so callers needn't special-case a race with removal.
        let url = registry.host(id)?.url ?? URL(string: "ws://invalid.invalid")!
        self.init(
            hostID: id, url: url, identity: identity,
            pinnedKey: { @MainActor [weak registry] in
                guard let host = registry?.host(id) else { throw HostRegistryError.unknownHost }
                return host.pinnedHostKey
            },
            pin: { @MainActor [weak registry] key in
                guard let registry else { throw HostRegistryError.unknownHost }
                try registry.pin(id, key: key)
            },
            headers: { @MainActor [weak registry] in
                guard let registry else { throw HostRegistryError.unknownHost }
                return try registry.headers(for: id)
            },
            deviceName: deviceName, clientKind: clientKind,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, pairingGrace: pairingGrace, pairingTimeout: pairingTimeout,
            dialer: dialer, status: status
        )
    }

    public func connect() async throws -> any DaemonLink {
        status(.connecting)
        // Read before dialling: a removed host or missing secret never opens a connection.
        _ = try await pinnedKey()
        let headers = try await headers()
        let deviceKey = try await identity.privateKey()
        let opened = OpenedTransport()
        return try await withTaskCancellationHandler {
            do {
                let base = try await dialer(url, headers)
                opened.set(base)
                try Task.checkCancellation()
                let secure = SecureTransport(base: base, role: .initiator, staticKey: deviceKey, handshakeTimeout: handshakeTimeout)
                opened.set(secure)
                try await secure.start()
                try Task.checkCancellation()
                let unpinned = try await checkHostKey(secure)
                guard let handshakeHash = secure.handshakeHash else { throw SecureTransportError.malformedHandshake }
                let client = await DaemonClient.open(transport: secure)
                opened.set(client)
                let welcome = try await sayHello(client, code: PairingCode.code(handshakeHash: handshakeHash), unpinned: unpinned)
                // Atomic with the cancellation handler: either the attempt was cancelled (the connection is closed
                // and this throws) or the link is handed over and a later cancellation leaves it alone.
                guard opened.commit() else { throw CancellationError() }
                status(.connected)
                return DaemonClientLink(client: client, welcome: welcome)
            } catch {
                await opened.close()
                // A trust failure is the person's to resolve, whatever else happened.
                if error is RemoteTrustError { throw error }
                // Cancelling closes the connection, so whatever failed first is the cancellation's doing.
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            opened.cancel()
        }
    }

    // MARK: Private

    /// Compares the host's key with the pin. On first contact (no pin) returns the presented key, unpinned: `sayHello`
    /// pins it only once the host proved to be in this handshake (a matching pairing code, or a welcome).
    private func checkHostKey(_ secure: SecureTransport) async throws -> String? {
        guard let actual = secure.peerStaticKey?.rawRepresentation.base64EncodedString() else {
            throw SecureTransportError.malformedHandshake
        }
        if let expected = try await pinnedKey() {
            try requireMatch(expected: expected, actual: actual)
            return nil
        }
        return actual
    }

    /// Trust on first use. Pairing is the check: the person compares the codes both ends derived from their own
    /// handshake (#162).
    private func pinFirstContact(_ actual: String) async throws {
        do {
            try await pin(actual)
        } catch {
            // Someone else pinned in the meantime (another window, a re-trust): compare with what they stored.
            guard let stored = try await pinnedKey() else { throw error }
            try requireMatch(expected: stored, actual: actual)
        }
    }

    private func requireMatch(expected: String, actual: String) throws {
        guard expected == actual else {
            status(.hostKeyChanged(expected: expected, actual: actual))
            throw RemoteTrustError.hostKeyMismatch(expected: expected, actual: actual)
        }
    }

    /// Hello; a pairing answer waits (same connection) for the result, then says hello again once approved.
    /// `code` is the pairing code derived from this end's handshake hash: the one shown, never the host's. `unpinned`
    /// (first contact) is pinned after a welcome or a matching code, never after a mismatch.
    private func sayHello(_ client: DaemonClient, code: String, unpinned: String?) async throws -> Welcome {
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: clientKind, transport: "remote", deviceName: deviceName)
        switch try await answer(to: hello, on: client) {
        case .welcome(let welcome):
            if let unpinned { try await pinFirstContact(unpinned) }
            return welcome
        case .pairing(let info):
            // Anything but six ASCII digits is a broken (or hostile) host.
            guard info.code.utf8.count == 6, info.code.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else {
                throw RemoteConnectError.unexpectedResponse
            }
            // The host derived its code from its own handshake: a different one means each end is in a different
            // handshake (someone in the middle). Past this, the code shown is this end's own.
            guard info.code == code else {
                status(.pairingCodeMismatch)
                throw RemoteTrustError.pairingCodeMismatch
            }
            if let unpinned { try await pinFirstContact(unpinned) }
            status(.awaitingPairing(info))
            do {
                try await waitForApproval(of: info, on: client)
                // Approved: the host now knows the key; anything but a welcome is a broken host.
                guard case .welcome(let welcome) = try await answer(to: hello, on: client) else {
                    throw RemoteConnectError.unexpectedResponse
                }
                return welcome
            } catch {
                // The pairing is over without a verdict of its own (closed, timed out, cancelled, broken host):
                // stop showing its code.
                if !Self.reportsStatus(error) { status(.connecting) }
                throw error
            }
        default:
            throw RemoteConnectError.unexpectedResponse
        }
    }

    /// Failures that report a status of their own when thrown.
    private static func reportsStatus(_ error: any Error) -> Bool {
        switch error {
        case is RemoteTrustError: true
        case let error as ProtocolError: error.code == .versionMismatch
        default: false
        }
    }

    /// The host's answer to `hello`, with failures mapped: busy/not paired to `RemoteConnectError`, the rest (version
    /// mismatch included) thrown as the `ProtocolError` itself.
    private func answer(to hello: Hello, on client: DaemonClient) async throws -> Response {
        let response = try await within(responseTimeout, orThrow: RemoteConnectError.timedOut) {
            try await client.request(.hello(hello))
        }
        guard case .failure(let error) = response else { return response }
        switch error.code {
        case .versionMismatch:
            status(.versionMismatch)
            throw error
        case .pairingBusy: throw RemoteConnectError.pairingBusy
        case .notPaired: throw RemoteConnectError.notPaired
        default: throw error
        }
    }

    /// Waits for this pairing's result (seq 0, before any welcome: the client holds it, so the link's `events` never
    /// replay it), bounded by its expiry (never more than `pairingTimeout` away) plus `pairingGrace`.
    private func waitForApproval(of info: PairingInfo, on client: DaemonClient) async throws {
        let untilExpiry = Duration.milliseconds(Int64(min(max(0, info.expiresAt.timeIntervalSinceNow), 365 * 24 * 3600) * 1000))
        let deadline = min(untilExpiry, pairingTimeout) + pairingGrace
        let outcome = try await within(deadline) {
            while true {
                let event = try await client.nextPreludeEvent()
                if case .pairingResult(let result) = event.event, result.id == info.id { return result.outcome }
            }
        }
        switch outcome ?? .expired {
        case .approved:
            return
        case .denied:
            status(.pairingDenied)
            throw RemoteTrustError.pairingDenied
        case .expired:
            status(.pairingExpired)
            throw RemoteTrustError.pairingExpired
        }
    }

    /// Runs `operation`, throwing `timeoutError` if it takes longer than `limit` (it is cancelled then).
    private func within<T: Sendable>(
        _ limit: Duration, orThrow timeoutError: any Error, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard let value = try await within(limit, operation) else { throw timeoutError }
        return value
    }

    /// Runs `operation`; nil if it takes longer than `limit` (it is cancelled then).
    private func within<T: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            defer { group.cancelAll() }
            let first = try await group.next() ?? nil
            try Task.checkCancellation()
            return first
        }
    }
}

/// What `connect` has opened so far, closed on failure or when the attempt is cancelled.
private final class OpenedTransport: Sendable {
    private struct State {
        var transport: (any FrameTransport)?
        var client: DaemonClient?
        var cancelled = false
        /// Handed over to the caller: cancelling the attempt no longer closes it.
        var committed = false
    }
    private let state = Mutex(State())

    /// Hands the connection over unless the attempt was cancelled first (then it is already closed).
    func commit() -> Bool {
        state.withLock { state in
            guard !state.cancelled else { return false }
            state.committed = true
            return true
        }
    }

    /// After cancellation, whatever arrives is closed at once (a dial that finishes anyway).
    func set(_ transport: any FrameTransport) {
        let cancelled = state.withLock { state -> Bool in
            state.transport = transport
            return state.cancelled
        }
        if cancelled { transport.cancel() }
    }

    func set(_ client: DaemonClient) {
        state.withLock { $0.client = client }
    }

    /// Synchronous for the transport (the client sees its connection end); `close()` also settles the client.
    func cancel() {
        let transport = state.withLock { state -> (any FrameTransport)? in
            guard !state.committed else { return nil }
            state.cancelled = true
            return state.transport
        }
        transport?.cancel()
    }

    func close() async {
        let (transport, client) = state.withLock { ($0.transport, $0.client) }
        transport?.cancel()
        await client?.close()
    }
}
