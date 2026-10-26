import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization

/// The default `makeHostKey`: a service built without one can't turn remote access on.
struct HostKeyUnavailable: Error, CustomStringConvertible {
    var description: String { "no host key store" }
}

/// How a connection reached the daemon. Decided by how it was adopted, never by what the client claims in `Hello`.
public enum ConnectionKind: Sendable, Equatable {
    case local
    /// `source` is the peer address, for the connection limiter.
    case remote(source: String)

    var isRemote: Bool { if case .remote = self { true } else { false } }
    /// What `Hello.transport` is stamped with before the handler sees it.
    var transportName: String { isRemote ? Self.remoteTransportName : Self.localTransportName }
    /// `Hello.transport` of a local-socket connection, as the handler sees it.
    static let localTransportName = "local"
    /// `Hello.transport` of a remote connection, as the handler sees it.
    static let remoteTransportName = "remote"
}

/// Remote access: the paired devices, the single pending pairing, the connection limits and the host key. Answers the
/// remote requests (`pairing.*`, `device.*`, `remote.status`, `remote.configure`, `remote.interfaces`); `DaemonServer`
/// runs the gate for `.remote` connections with what it holds.
actor RemoteService {
    /// What `remote.configure` changes live. Behind a lock: `DaemonServer`'s gate reads it from nonisolated code.
    private struct Live {
        var current: ResolvedRemote
        var hostKey: Curve25519.KeyAgreement.PrivateKey?
        var invitations: InvitationCoordinator?
    }

    private nonisolated let live: Mutex<Live>
    /// The host's Noise static key; nil until remote access is first on (it stays loaded when turned off again, the gate
    /// checks `enabled`).
    nonisolated var hostKey: Curve25519.KeyAgreement.PrivateKey? { live.withLock { $0.hostKey } }
    nonisolated var enabled: Bool { live.withLock { $0.current.enabled } }
    /// Whether an unknown device may pair only with an invitation (the gate enforces it).
    nonisolated var invitationOnly: Bool { live.withLock { $0.current.invitationOnly } }
    /// The open pairing invitation; nil while there is no host key.
    nonisolated var invitations: InvitationCoordinator? { live.withLock { $0.invitations } }
    /// The remote configuration in force (as last written to `config.json`).
    nonisolated var current: ResolvedRemote { live.withLock { $0.current } }
    nonisolated let devices: DeviceStore
    nonisolated let pairing: PairingCoordinator
    nonisolated let limiter: ConnectionLimiter
    private let interfaceAddresses: @Sendable () -> [String]
    private let listInterfaces: @Sendable () -> [RemoteInterface]
    private let configWriter: RemoteConfigWriter?
    private let makeHostKey: @Sendable () throws -> Curve25519.KeyAgreement.PrivateKey
    private let hostName: String
    private let invitationLifetime: Duration
    nonisolated let handshakeTimeout: Duration
    /// How long a handshaken connection has to send its first valid hello (unknown and paired devices alike). Once a
    /// pairing is pending the pairing timeout bounds it instead.
    nonisolated let helloTimeout: Duration
    /// How long an approved connection has to say hello again.
    nonisolated let approvedHelloGrace: Duration
    /// The clock the pairing timeout and the hello deadlines run on.
    nonisolated let clock: any Clock<Duration>
    private let state: StateStore
    /// Why remote access is configured on but can't run (an unusable host key); reported in `remote.status`. Cleared by
    /// a successful `remote.configure`.
    private var startupFailure: String?
    /// What the listener reports: the "host:port" addresses bound, and the failures of those that aren't (joined, and
    /// per bind address).
    private var listening: [String] = []
    private var listenerFailure: String?
    private var listenerFailures: [String: String] = [:]
    /// The sequence number of the snapshot recorded last (`recordListener`).
    private var listenerSequence: UInt64 = 0
    /// Set by `DaemonServer` when it is created with this service: closes a revoked device's live connections.
    private nonisolated let disconnector = Mutex<(@Sendable (String) -> Void)?>(nil)
    /// Set by `DaemonServer` too: closes every live remote connection (remote access turned off or moved).
    private nonisolated let remoteDisconnector = Mutex<(@Sendable () -> Void)?>(nil)
    /// Set by `Daemon`: rebinds the listener to a new configuration; returns once each address has bound or failed.
    private nonisolated let reconfigurer = Mutex<(@Sendable (ResolvedRemote) async -> Void)?>(nil)
    /// `remote.configure` calls run one at a time (validate, write, apply, rebind), in arrival order.
    private var configuring = false
    private var configureWaiters: [CheckedContinuation<Void, Never>] = []
    /// True while a configure that moves the listening addresses (enabled flipped, bind or port changed) is applying.
    private var movingAddresses = false
    /// Internal for tests (configure calls waiting for their turn).
    var queuedConfigures: Int { configureWaiters.count }
    /// Set by `shutdown`: `remote.configure` is refused from then on (it would write config.json or install an invitation
    /// coordinator nobody shuts down).
    private var isShutDown = false

    /// - Parameters:
    ///   - current: The configuration loaded at startup; `remote.configure` resolves its changes over it.
    ///   - configWriter: Where `remote.configure` persists the configuration; nil writes nothing (tests).
    ///   - makeHostKey: Loads or creates the host key when remote access is turned on and none is loaded.
    ///   - listInterfaces: What `remote.interfaces` answers.
    init(
        hostKey: Curve25519.KeyAgreement.PrivateKey?, devices: DeviceStore, state: StateStore,
        limiter: ConnectionLimiter = ConnectionLimiter(), pairingTimeout: Duration = .seconds(120),
        handshakeTimeout: Duration = .seconds(10), helloTimeout: Duration = .seconds(15),
        approvedHelloGrace: Duration = .seconds(15), clock: any Clock<Duration> = ContinuousClock(),
        startupFailure: String? = nil, hostName: String = ProcessInfo.processInfo.hostName,
        invitationLifetime: Duration = .seconds(300), interfaceAddresses: @escaping @Sendable () -> [String] = { [] },
        current: ResolvedRemote? = nil, configWriter: RemoteConfigWriter? = nil,
        makeHostKey: @escaping @Sendable () throws -> Curve25519.KeyAgreement.PrivateKey = { throw HostKeyUnavailable() },
        listInterfaces: @escaping @Sendable () -> [RemoteInterface] = { InterfaceLister.list() }
    ) {
        self.startupFailure = startupFailure
        self.devices = devices
        self.state = state
        self.limiter = limiter
        self.handshakeTimeout = handshakeTimeout
        self.helloTimeout = helloTimeout
        self.approvedHelloGrace = approvedHelloGrace
        self.clock = clock
        self.interfaceAddresses = interfaceAddresses
        self.listInterfaces = listInterfaces
        self.configWriter = configWriter
        self.makeHostKey = makeHostKey
        self.hostName = hostName
        self.invitationLifetime = invitationLifetime
        // Pairing notices carry no state: they go to clients as notices (DaemonServer keeps them from remote ones).
        pairing = PairingCoordinator(
            timeout: pairingTimeout, notify: { await state.publishNotice($0) }, deviceStore: devices, clock: clock
        )
        live = Mutex(Live(
            current: current ?? ResolvedRemote(enabled: false, bind: [], port: ResolvedRemote.defaultPort), hostKey: hostKey,
            invitations: hostKey.map {
                Self.makeInvitations(
                    key: $0, hostName: hostName, lifetime: invitationLifetime, state: state, devices: devices, clock: clock
                )
            }
        ))
    }

    private static func makeInvitations(
        key: Curve25519.KeyAgreement.PrivateKey, hostName: String, lifetime: Duration, state: StateStore,
        devices: DeviceStore, clock: any Clock<Duration>
    ) -> InvitationCoordinator {
        InvitationCoordinator(
            hostKey: key.publicKey.rawRepresentation, hostName: hostName, lifetime: lifetime,
            notify: { await state.publishNotice($0) }, deviceStore: devices, clock: clock
        )
    }

    nonisolated func onDisconnect(_ disconnect: @escaping @Sendable (String) -> Void) {
        disconnector.withLock { $0 = disconnect }
    }

    nonisolated func onDisconnectAll(_ disconnect: @escaping @Sendable () -> Void) {
        remoteDisconnector.withLock { $0 = disconnect }
    }

    nonisolated func onReconfigure(_ reconfigure: @escaping @Sendable (ResolvedRemote) async -> Void) {
        reconfigurer.withLock { $0 = reconfigure }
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
            case .remoteConfigure(let params):
                return .remoteStatus(try await configure(params))
            case .remoteInterfaces:
                return .remoteInterfaces(listInterfaces())
            case .invitationCreate:
                // A configure that moves remote access is waiting for the listener with the old addresses still
                // recorded: an invitation made now would name them.
                if movingAddresses { throw ProtocolError(code: .remoteUnavailable, message: "Remote access is being reconfigured.") }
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

    /// The addresses a remote device can dial now, for its welcome (#178): never loopback, nil when there are none or
    /// while a configure that moves the addresses runs (`listening` is stale then).
    func advertisedRoutes() -> [String]? {
        if movingAddresses { return nil }
        let urls = InvitationURLs.build(listening: listening, interfaces: interfaceAddresses(), includeLoopback: false)
        return urls.isEmpty ? nil : urls
    }

    /// `enabled`, `bind` and `port` are the configuration; `failure` says why remote access configured on isn't (fully)
    /// running, `bindFailures` which address failed (nil when none did).
    func status() async -> RemoteStatus {
        let current = current
        return RemoteStatus(
            enabled: current.enabled, listening: listening, failure: startupFailure ?? listenerFailure,
            connections: await limiter.adoptedCount, pendingPairing: await pairing.pending,
            invitation: await invitations?.open, invitationOnly: current.invitationOnly, bind: current.bind,
            port: current.port, bindFailures: listenerFailures.isEmpty ? nil : listenerFailures
        )
    }

    /// `remote.configure`: validates `params` over the current configuration, loads the host key if turning on needs
    /// one, writes `config.json`, then applies it (closing remote connections and the open invitation when remote
    /// access is turned off or moves) and rebinds the listener. A refusal (`invalidRequest`, `remoteUnavailable`)
    /// changes nothing; a bind failure doesn't fail it (the status answered shows it). Calls run one at a time, and
    /// `invitation.create` is refused while one runs. After `shutdown` it is refused (`remoteUnavailable`).
    func configure(_ params: RemoteConfigureParams) async throws -> RemoteStatus {
        try refuseIfShutDown()
        await beginConfiguring()
        defer { endConfiguring() }
        // Shutdown may have landed while this call waited for its turn.
        try refuseIfShutDown()
        let old = current
        let new = try RemoteConfigValidator.resolve(params, over: old)
        // Cleared by `endConfiguring`. An invitationOnly-only change leaves the addresses alone and refuses nothing.
        movingAddresses = old.enabled != new.enabled || old.bind != new.bind || old.port != new.port
        var key = hostKey
        if new.enabled, key == nil {
            do {
                key = try makeHostKey()
            } catch {
                throw ProtocolError(code: .remoteUnavailable, message: "remote access can't start: \(String(describing: error))")
            }
        }
        try configWriter?.write(new)
        let (name, lifetime, store, devices, clock) = (self.hostName, self.invitationLifetime, self.state, self.devices, self.clock)
        live.withLock { live in
            live.current = new
            live.hostKey = key
            if live.invitations == nil, let key {
                live.invitations = Self.makeInvitations(
                    key: key, hostName: name, lifetime: lifetime, state: store, devices: devices, clock: clock
                )
            }
        }
        startupFailure = nil
        let moved = old.enabled && (!new.enabled || old.bind != new.bind || old.port != new.port)
        if moved {
            // An invitation names the addresses; remote peers re-dial (and are refused when remote access is off).
            await invitations?.cancelOpen()
            remoteDisconnector.withLock { $0 }?()
        }
        await reconfigurer.withLock { $0 }?(new)
        // Belt and braces: nothing may have opened an invitation naming the old addresses while the listener rebound.
        if moved { await invitations?.cancelOpen() }
        return await status()
    }

    private func refuseIfShutDown() throws {
        if isShutDown { throw ProtocolError(code: .remoteUnavailable, message: "The daemon is shutting down.") }
    }

    /// Waits for the configure call ahead of this one, if any (FIFO).
    private func beginConfiguring() async {
        guard configuring else {
            configuring = true
            return
        }
        // Resumed by `endConfiguring`, which hands the turn over (`configuring` stays true).
        await withCheckedContinuation { configureWaiters.append($0) }
    }

    private func endConfiguring() {
        movingAddresses = false
        if configureWaiters.isEmpty {
            configuring = false
        } else {
            configureWaiters.removeFirst().resume()
        }
    }

    /// Called by `RemoteListener` whenever an address binds, fails or recovers. `sequence` grows with each snapshot;
    /// one older than the last recorded (overlapping calls landing out of order) is dropped. `failures` is per bind
    /// address.
    func recordListener(listening: [String], failure: String?, failures: [String: String] = [:], sequence: UInt64) {
        guard sequence > listenerSequence else { return }
        listenerSequence = sequence
        self.listening = listening
        listenerFailure = failure
        listenerFailures = failures
    }

    /// Ends the pending pairing (its device is told it expired) and refuses new ones, and `remote.configure` from now on.
    func shutdown() async {
        isShutDown = true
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
