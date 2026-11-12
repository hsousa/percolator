import Foundation
import PercolatorClient
import PercolatorProtocol

/// Another device (an iPhone: `clientKind: .ios`, so Settings > Devices shows its kind) asking a harness daemon to pair,
/// over its loopback remote listener: a real `RemoteConnector` (Noise, pairing, host-key pin) with a fresh identity in an
/// `InMemorySecretStore`. Every status the connector reports is kept, so a test can read the pairing code it derived and
/// see it asked to pair (again).
final class RemoteDevice: @unchecked Sendable {
    let name: String
    private let connector: RemoteConnector
    private let lock = NSLock()
    private var reported: [RemoteHostStatus] = []
    private var attempt: Task<any DaemonLink, any Error>?

    init(url: URL, name: String) {
        self.name = name
        let pinned = PinBox()
        let sink = StatusSink()
        connector = RemoteConnector(
            hostID: "harness", url: url, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pinned.key }, pin: { pinned.key = $0 }, deviceName: name, clientKind: .ios,
            status: { sink.report($0) }
        )
        sink.device = self
    }

    /// A device pairing from an invitation link: every route of the link, its key pinned up front, the invitation
    /// keying the invited handshake and proven in Hello (no prompt on the host).
    init(link: PairingLink, name: String) {
        self.name = name
        let pinned = PinBox()
        pinned.key = link.hostKey.base64EncodedString()
        let sink = StatusSink()
        let routes = link.urls.compactMap { URL(string: $0) }
        connector = RemoteConnector(
            hostID: "harness-invited", routes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pinned.key }, pin: { pinned.key = $0 }, deviceName: name, clientKind: .ios,
            invitation: PairingInvitation(link: link).map { PairingInvitationBox($0) },
            status: { sink.report($0) }
        )
        sink.device = self
    }

    var statuses: [RemoteHostStatus] { lock.withLock { reported } }

    /// Starts a connect (pairing if the host doesn't know this device); `link()` awaits it.
    func connect() {
        lock.withLock {
            reported = []
            attempt?.cancel()
            attempt = Task { [connector] in try await connector.connect() }
        }
    }

    /// The pairing request this device's latest connect is waiting on, once the host answered with one.
    func waitForPairing(timeout: Duration = .seconds(20)) async throws -> PairingInfo {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            for status in statuses.reversed() {
                if case let .awaitingPairing(info) = status { return info }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarnessError.timedOut("\(name) to be asked to pair (statuses: \(statuses))")
    }

    /// The latest connect's outcome: the link once connected (approved), or its error (denied, revoked, ...).
    func link(timeout: Duration = .seconds(30)) async throws -> any DaemonLink {
        guard let attempt = lock.withLock({ attempt }) else { throw HarnessError.timedOut("\(name) to connect (never started)") }
        let name = self.name
        return try await withThrowingTaskGroup(of: (any DaemonLink)?.self) { group in
            group.addTask { try await attempt.value }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let link = try await group.next() ?? nil else {
                attempt.cancel()
                throw HarnessError.timedOut("\(name) to connect")
            }
            return link
        }
    }

    /// Stops a connect still under way (a pending pairing is dropped with its connection).
    func cancel() {
        lock.withLock { attempt?.cancel() }
    }

    fileprivate func record(_ status: RemoteHostStatus) {
        lock.withLock { reported.append(status) }
    }
}

/// The host key this device pinned on first contact (in memory, like its identity).
private final class PinBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    var key: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Forwards the connector's statuses to its device (set right after the connector is made).
private final class StatusSink: @unchecked Sendable {
    weak var device: RemoteDevice?

    func report(_ status: RemoteHostStatus) {
        device?.record(status)
    }
}
