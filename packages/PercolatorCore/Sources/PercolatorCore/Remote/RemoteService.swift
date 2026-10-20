import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization

/// How a connection reached the daemon. Decided by how it was adopted, never by what the client claims in `Hello`.
public enum ConnectionKind: Sendable, Equatable {
    case local
    /// `source` is the peer address, for the connection limiter.
    case remote(source: String)

    var isRemote: Bool { if case .remote = self { true } else { false } }
    /// What `Hello.transport` is stamped with before the handler sees it.
    var transportName: String { isRemote ? "remote" : "local" }
}

/// Remote access: the paired devices, the single pending pairing, the connection limits and the host key. Answers the
/// remote requests (`pairing.*`, `device.*`, `remote.status`); `DaemonServer` runs the gate for `.remote` connections
/// with what it holds.
actor RemoteService {
    /// The host's Noise static key; nil when remote access is off (no remote connection is served then).
    nonisolated let hostKey: Curve25519.KeyAgreement.PrivateKey?
    nonisolated let enabled: Bool
    nonisolated let devices: DeviceStore
    nonisolated let pairing: PairingCoordinator
    nonisolated let limiter: ConnectionLimiter
    /// Whether an unknown device may pair only with an invitation (the gate enforces it).
    nonisolated let invitationOnly: Bool
    /// The open pairing invitation; nil when there is no host key.
    nonisolated let invitations: InvitationCoordinator?
    private let interfaceAddresses: @Sendable () -> [String]
    nonisolated let handshakeTimeout: Duration
    /// How long a handshaken connection has to send its first valid hello (unknown and paired devices alike). Once a
    /// pairing is pending the pairing timeout bounds it instead.
    nonisolated let helloTimeout: Duration
    /// How long an approved connection has to say hello again.
    nonisolated let approvedHelloGrace: Duration
    /// The clock the pairing timeout and the hello deadlines run on.
    nonisolated let clock: any Clock<Duration>
    private let state: StateStore
    /// Why remote access is configured on but can't run (an unusable host key); reported in `remote.status`.
    private let startupFailure: String?
    /// What the listener reports: the "host:port" addresses bound, and the failures of those that aren't.
    private var listening: [String] = []
    private var listenerFailure: String?
    /// The sequence number of the snapshot recorded last (`recordListener`).
    private var listenerSequence: UInt64 = 0
    /// Set by `DaemonServer` when it is created with this service: closes a revoked device's live connections.
    private nonisolated let disconnector = Mutex<(@Sendable (String) -> Void)?>(nil)

    init(
        enabled: Bool, hostKey: Curve25519.KeyAgreement.PrivateKey?, devices: DeviceStore, state: StateStore,
        limiter: ConnectionLimiter = ConnectionLimiter(), pairingTimeout: Duration = .seconds(120),
        handshakeTimeout: Duration = .seconds(10), helloTimeout: Duration = .seconds(15),
        approvedHelloGrace: Duration = .seconds(15), clock: any Clock<Duration> = ContinuousClock(),
        startupFailure: String? = nil, invitationOnly: Bool = false, hostName: String = ProcessInfo.processInfo.hostName,
        invitationLifetime: Duration = .seconds(300), interfaceAddresses: @escaping @Sendable () -> [String] = { [] }
    ) {
        self.enabled = enabled
        self.startupFailure = startupFailure
        self.hostKey = hostKey
        self.devices = devices
        self.state = state
        self.limiter = limiter
        self.handshakeTimeout = handshakeTimeout
        self.helloTimeout = helloTimeout
        self.approvedHelloGrace = approvedHelloGrace
        self.clock = clock
        self.invitationOnly = invitationOnly
        self.interfaceAddresses = interfaceAddresses
        // Pairing notices carry no state: they go to clients as notices (DaemonServer keeps them from remote ones).
        pairing = PairingCoordinator(
            timeout: pairingTimeout, notify: { await state.publishNotice($0) }, deviceStore: devices, clock: clock
        )
        invitations = hostKey.map { key in
            InvitationCoordinator(
                hostKey: key.publicKey.rawRepresentation, hostName: hostName, lifetime: invitationLifetime,
                notify: { await state.publishNotice($0) }, deviceStore: devices, clock: clock
            )
        }
    }

    nonisolated func onDisconnect(_ disconnect: @escaping @Sendable (String) -> Void) {
        disconnector.withLock { $0 = disconnect }
    }

    /// The answer to a remote request, or nil for any other request.
    func handle(_ request: Request) async -> Response? {
        do {
            switch request {
            case .pairingApprove(let id):
                // One step on the coordinator: the request approved is the one echoed.
                let (info, _) = try await pairing.approve(id: id)
                await publishDevices()
                return .pairing(info)
            case .pairingDeny(let id):
                return .pairing(try await pairing.deny(id: id))
            case .deviceList:
                return .devices(await devices.all())
            case .deviceRevoke(let id):
                // A device revoking itself from its own remote connection may never get this answer: its connection is
                // closed while the request is still in flight.
                guard try await devices.remove(id: id) != nil else {
                    throw ProtocolError(code: .notFound, message: "No such device.")
                }
                // Removed first: a connection being admitted now re-checks the store after registering its device.
                disconnector.withLock { $0 }?(id)
                await publishDevices()
                return .accepted
            case .remoteStatus:
                return .remoteStatus(await status())
            case .invitationCreate:
                if let reason = unavailableReason() { throw ProtocolError(code: .remoteUnavailable, message: reason) }
                guard let invitations else { throw ProtocolError(code: .remoteUnavailable, message: "Remote access isn't running.") }
                let urls = InvitationURLs.build(listening: listening, interfaces: interfaceAddresses())
                guard !urls.isEmpty else { throw ProtocolError(code: .remoteUnavailable, message: "No address to put in an invitation.") }
                return .invitation(try await invitations.create(urls: urls))
            case .invitationCancel(let id):
                guard let invitations else { throw ProtocolError(code: .notFound, message: "No such invitation.") }
                try await invitations.cancel(id: id)
                return .accepted
            default:
                return nil
            }
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    /// `enabled` is the configuration; `failure` says why remote access configured on isn't (fully) running.
    func status() async -> RemoteStatus {
        RemoteStatus(
            enabled: enabled, listening: listening, failure: startupFailure ?? listenerFailure,
            connections: await limiter.adoptedCount, pendingPairing: await pairing.pending,
            invitation: await invitations?.open, invitationOnly: invitationOnly
        )
    }

    /// Called by `RemoteListener` whenever an address binds, fails or recovers. `sequence` grows with each snapshot;
    /// one older than the last recorded (overlapping calls landing out of order) is dropped.
    func recordListener(listening: [String], failure: String?, sequence: UInt64) {
        guard sequence > listenerSequence else { return }
        listenerSequence = sequence
        self.listening = listening
        listenerFailure = failure
    }

    /// Ends the pending pairing (its device is told it expired) and refuses new ones.
    func shutdown() async {
        await pairing.shutdown()
        await invitations?.shutdown()
    }

    /// The listener stopped: an invitation (it names addresses) can no longer be redeemed.
    func listenerStopped() async {
        await invitations?.cancelOpen()
    }

    /// Why an invitation can't be made now, or nil.
    private func unavailableReason() -> String? {
        if !enabled { return "Remote access is off." }
        if let startupFailure { return "Remote access isn't running: \(startupFailure)" }
        if hostKey == nil { return "Remote access isn't running." }
        if listening.isEmpty {
            return listenerFailure.map { "No remote address is listening: \($0)" } ?? "No remote address is listening."
        }
        return nil
    }

    func publishDevices() async {
        let (list, revision) = await devices.listing()
        await state.setDevices(list, revision: revision)
    }
}
