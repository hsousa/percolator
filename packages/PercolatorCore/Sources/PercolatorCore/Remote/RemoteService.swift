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
    /// This Mac's interfaces (the seam); the listener resolves networks with the same one.
    nonisolated let listInterfaces: @Sendable () -> [RemoteInterface]
    /// Reads this Mac's route names (`RouteNameReader.read`; the seam). Runs only while remote access is on.
    private nonisolated let readRouteNames: (@Sendable () async -> RouteNames)?
    private let configWriter: RemoteConfigWriter?
    private let makeHostKey: @Sendable () throws -> Curve25519.KeyAgreement.PrivateKey
    private let hostName: @Sendable () -> String
    private let invitationLifetime: Duration
    nonisolated let handshakeTimeout: Duration
    /// How long a handshaken connection has to send its first valid hello (unknown and paired devices alike). Once a
    /// pairing is pending the pairing timeout bounds it instead.
    nonisolated let helloTimeout: Duration
    /// How long an approved connection has to say hello again.
    nonisolated let approvedHelloGrace: Duration
    /// The clock the pairing timeout and the hello deadlines run on.
    nonisolated let clock: any Clock<Duration>
    /// How long one send of the remote gate (an answer to a not-yet-admitted connection, its pairing's outcome) may take
    /// before the connection is closed (#525): a peer that stops reading can't stall the gate.
    nonisolated let gateSendTimeout: Duration
    /// The clock `gateSendTimeout` runs on (apart from `clock`, so the gate's sends never add sleepers to it).
    nonisolated let gateSendClock: any Clock<Duration>
    private let state: StateStore
    /// The relay origins `push.register` may name (`push.relays`, canonical; read per request).
    nonisolated let pushRelays: @Sendable () -> [String]
    /// Why remote access is configured on but can't run (an unusable host key); reported in `remote.status`. Cleared by
    /// a successful `remote.configure`.
    private var startupFailure: String?
    /// What the listener reports: the "host:port" addresses bound, and the failures of those that aren't (joined, and
    /// per bind address).
    private var listening: [String] = []
    private var listenerFailure: String?
    private var listenerFailures: [String: String] = [:]
    /// The names routes carry besides addresses (#968), read by `refreshRouteNames`.
    private var routeNames = RouteNames()
    private var routeNamesGeneration: UInt64 = 0
    private var routeNamesTask: Task<Void, Never>?
    /// The sequence number of the snapshot recorded last (`recordListener`).
    private var listenerSequence: UInt64 = 0
    /// Set by `DaemonServer` when it is created with this service: closes a revoked device's live connections.
    private nonisolated let disconnector = Mutex<(@Sendable (String) -> Void)?>(nil)
    /// Set by `DaemonServer` too: closes every live remote connection (remote access turned off or moved).
    private nonisolated let remoteDisconnector = Mutex<(@Sendable () -> Void)?>(nil)
    /// Set by `Daemon`: rebinds the listener to a new configuration; returns once each address has bound or failed.
    private nonisolated let reconfigurer = Mutex<(@Sendable (ResolvedRemote) async -> Void)?>(nil)
    /// Set by `DaemonServer`: the ids of the devices with a live adopted connection (`Device.connected`).
    private nonisolated let connectedDevices = Mutex<(@Sendable () -> Set<String>)?>(nil)
    /// The connected devices whose app is in front (`DaemonServer.foregroundDeviceIDs`, #1196).
    private nonisolated let foregroundDevices = Mutex<(@Sendable () -> Set<String>)?>(nil)
    /// Runs `publishStatus` after each pairing or invitation notice (the coordinators are made before `self` exists).
    private nonisolated let statusRelay: StatusRelay
    /// The `remote.status` last published, so an unchanged status isn't published again.
    private var lastPublishedStatus: RemoteStatus?
    /// `publishStatus` calls run one at a time, in arrival order, so the last published status is never older than the
    /// state when the last call began.
    private var publishingStatus = false
    private var publishWaiters: [CheckedContinuation<Void, Never>] = []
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
    ///   - listInterfaces: What `remote.interfaces` answers; also what wildcard binds expand to and routes rank by.
    init(
        hostKey: Curve25519.KeyAgreement.PrivateKey?, devices: DeviceStore, state: StateStore,
        limiter: ConnectionLimiter = ConnectionLimiter(), pairingTimeout: Duration = .seconds(120),
        handshakeTimeout: Duration = .seconds(10), helloTimeout: Duration = .seconds(15),
        approvedHelloGrace: Duration = .seconds(15), clock: any Clock<Duration> = ContinuousClock(),
        gateSendTimeout: Duration = .seconds(10), gateSendClock: any Clock<Duration> = ContinuousClock(),
        startupFailure: String? = nil,
        hostName: @escaping @Sendable () -> String = { HostName.resolve(configured: nil, computerName: HostName.systemComputerName()) },
        invitationLifetime: Duration = .seconds(300),
        current: ResolvedRemote? = nil, configWriter: RemoteConfigWriter? = nil,
        makeHostKey: @escaping @Sendable () throws -> Curve25519.KeyAgreement.PrivateKey = { throw HostKeyUnavailable() },
        listInterfaces: @escaping @Sendable () -> [RemoteInterface] = { InterfaceLister.list() },
        readRouteNames: (@Sendable () async -> RouteNames)? = nil,
        pushRelays: @escaping @Sendable () -> [String] = { [PushRelay.defaultOrigin] }
    ) {
        self.readRouteNames = readRouteNames
        self.pushRelays = pushRelays
        self.startupFailure = startupFailure
        self.devices = devices
        self.state = state
        self.limiter = limiter
        self.handshakeTimeout = handshakeTimeout
        self.helloTimeout = helloTimeout
        self.approvedHelloGrace = approvedHelloGrace
        self.clock = clock
        self.gateSendTimeout = gateSendTimeout
        self.gateSendClock = gateSendClock
        self.listInterfaces = listInterfaces
        self.configWriter = configWriter
        self.makeHostKey = makeHostKey
        self.hostName = hostName
        self.invitationLifetime = invitationLifetime
        let relay = StatusRelay()
        statusRelay = relay
        // Pairing notices carry no state: they go to clients as notices (DaemonServer keeps them from remote ones). Each
        // one changes the status (`pendingPairing`), which follows it.
        pairing = PairingCoordinator(
            timeout: pairingTimeout,
            notify: {
                await state.publishNotice($0)
                await relay.fire()
            },
            deviceStore: devices, clock: clock
        )
        live = Mutex(Live(
            current: current ?? ResolvedRemote(enabled: false, bind: [], port: ResolvedRemote.defaultPort), hostKey: hostKey,
            invitations: hostKey.map {
                Self.makeInvitations(
                    key: $0, hostName: hostName, lifetime: invitationLifetime, state: state, devices: devices, clock: clock,
                    relay: relay
                )
            }
        ))
        relay.set { [weak self] in await self?.publishStatus() }
    }

    /// Each invitation notice (an invitation ended) changes the status (`invitation`), which follows it.
    private static func makeInvitations(
        key: Curve25519.KeyAgreement.PrivateKey, hostName: @escaping @Sendable () -> String, lifetime: Duration, state: StateStore,
        devices: DeviceStore, clock: any Clock<Duration>, relay: StatusRelay
    ) -> InvitationCoordinator {
        InvitationCoordinator(
            hostKey: key.publicKey.rawRepresentation, hostName: hostName, lifetime: lifetime,
            notify: {
                await state.publishNotice($0)
                await relay.fire()
            },
            deviceStore: devices, clock: clock
        )
    }

    nonisolated func onDisconnect(_ disconnect: @escaping @Sendable (String) -> Void) {
        disconnector.withLock { $0 = disconnect }
    }

    nonisolated func onDisconnectAll(_ disconnect: @escaping @Sendable () -> Void) {
        remoteDisconnector.withLock { $0 = disconnect }
    }

    nonisolated func onConnectedDevices(_ provider: @escaping @Sendable () -> Set<String>) {
        connectedDevices.withLock { $0 = provider }
    }

    nonisolated func connectedDevicesProvider() -> (@Sendable () -> Set<String>)? {
        connectedDevices.withLock { $0 }
    }

    nonisolated func onForegroundDevices(_ provider: @escaping @Sendable () -> Set<String>) {
        foregroundDevices.withLock { $0 = provider }
    }

    nonisolated func foregroundDevicesProvider() -> (@Sendable () -> Set<String>)? {
        foregroundDevices.withLock { $0 }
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
                await publishStatus()
                return .pairing(info)
            case .pairingDeny(let id):
                let info = try await pairing.deny(id: id)
                await publishStatus()
                return .pairing(info)
            case .deviceList:
                return .devices(await deviceListing().devices)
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
                let urls = InvitationURLs.build(listening: listening, interfaces: listInterfaces(), names: routeNames)
                guard !urls.isEmpty else { throw ProtocolError(code: .remoteUnavailable, message: "No address to put in an invitation.") }
                let subnets = InvitationURLs.lanSubnets(listening: listening, interfaces: listInterfaces())
                let invitation = try await invitations.create(urls: urls, lanSubnets: subnets)
                await publishStatus()
                return .invitation(invitation)
            case .invitationCancel(let id):
                guard let invitations else { throw ProtocolError(code: .notFound, message: "No such invitation.") }
                try await invitations.cancel(id: id)
                await publishStatus()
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
        let urls = InvitationURLs.build(listening: listening, interfaces: listInterfaces(), names: routeNames, includeLoopback: false)
        return urls.isEmpty ? nil : urls
    }

    /// The LAN subnets of the bound addresses, for the welcome and invitations (#969); nil while a configure that moves
    /// the addresses runs (`listening` is stale then).
    func advertisedLANSubnets() -> [String]? {
        movingAddresses ? nil : InvitationURLs.lanSubnets(listening: listening, interfaces: listInterfaces())
    }

    /// Reads the route names again (remote access turned on, a network change, the daemon starting); while remote access
    /// is off it drops them and reads nothing. A read that a later refresh overtook is dropped.
    func refreshRouteNames() async {
        routeNamesGeneration &+= 1
        let generation = routeNamesGeneration
        guard enabled else {
            routeNames = RouteNames()
            return
        }
        let names = await readRouteNames?() ?? RouteNames()
        guard generation == routeNamesGeneration else { return }
        routeNames = names
    }

    /// `refreshRouteNames` in the background (the daemon starting: the Tailscale CLI may take a while); `shutdown` cancels it.
    func startRouteNames() {
        routeNamesTask?.cancel()
        routeNamesTask = Task { await self.refreshRouteNames() }
    }

    /// `enabled`, `bind` and `port` are the configuration; `failure` says why remote access configured on isn't (fully)
    /// running, `bindFailures` which address failed (nil when none did).
    func status() async -> RemoteStatus {
        let current = current
        return RemoteStatus(
            enabled: current.enabled, listening: listening, failure: startupFailure ?? listenerFailure,
            connections: await limiter.adoptedCount, pendingPairing: await pairing.pending,
            invitation: await invitations?.open, invitationOnly: current.invitationOnly, bind: current.bind,
            port: current.port, bindFailures: listenerFailures.isEmpty ? nil : listenerFailures,
            hostKey: hostKey?.publicKey.rawRepresentation.base64URL, networks: current.networks
        )
    }

    /// Publishes `remote.status` (a notice for every connection) unless it equals the one
    /// published last. Calls run one at a time in arrival order, so the status a call publishes is read after every change
    /// that preceded the call. Every change is published once; a configure that rebinds may also publish from
    /// `recordListener` (once per distinct listener snapshot) on top of configure's own final publish.
    func publishStatus() async {
        if publishingStatus {
            // Resumed by the call ahead, which hands the turn over (`publishingStatus` stays true).
            await withCheckedContinuation { publishWaiters.append($0) }
        } else {
            publishingStatus = true
        }
        defer {
            if publishWaiters.isEmpty { publishingStatus = false } else { publishWaiters.removeFirst().resume() }
        }
        let status = await status()
        guard status != lastPublishedStatus else { return }
        lastPublishedStatus = status
        await state.publishNotice(.remoteStatusUpdated(status))
    }

    /// A remote connection was admitted as a paired device, or one that was ended: republishes the device list (its
    /// `connected` flags) and the status (its `connections`).
    func connectionsChanged() async {
        await publishDevices()
        await publishStatus()
    }

    /// `remote.configure`: validates `params` over the current configuration, loads the host key if turning on needs
    /// one, writes `config.json`, then applies it (closing remote connections and the open invitation when remote
    /// access is turned off or moves) and rebinds the listener. A refusal (`invalidRequest`, `configFileInvalid`, `remoteUnavailable`)
    /// changes nothing; a bind failure doesn't fail it (the status answered shows it). Calls run one at a time, and
    /// `invitation.create` is refused while one runs. After `shutdown` it is refused (`remoteUnavailable`).
    func configure(_ params: RemoteConfigureParams) async throws -> RemoteStatus {
        try refuseIfShutDown()
        await beginConfiguring()
        defer { endConfiguring() }
        // Shutdown may have landed while this call waited for its turn.
        try refuseIfShutDown()
        let old = current
        let new = try RemoteConfigValidator.resolve(params, over: old, defaultNetworks: defaultNetworks())
        // Cleared by `endConfiguring`. An invitationOnly-only change leaves the addresses alone and refuses nothing.
        movingAddresses = old.enabled != new.enabled || old.bind != new.bind || old.port != new.port || old.networks != new.networks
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
        let relay = statusRelay
        live.withLock { live in
            live.current = new
            live.hostKey = key
            if live.invitations == nil, let key {
                live.invitations = Self.makeInvitations(
                    key: key, hostName: name, lifetime: lifetime, state: store, devices: devices, clock: clock, relay: relay
                )
            }
        }
        startupFailure = nil
        let moved = old.enabled && (!new.enabled || old.bind != new.bind || old.port != new.port || old.networks != new.networks)
        if moved {
            // An invitation names the addresses; remote peers re-dial (and are refused when remote access is off).
            await invitations?.cancelOpen()
            remoteDisconnector.withLock { $0 }?()
        }
        await reconfigurer.withLock { $0 }?(new)
        if old.enabled != new.enabled { await refreshRouteNames() }
        // Belt and braces: nothing may have opened an invitation naming the old addresses while the listener rebound.
        if moved { await invitations?.cancelOpen() }
        await publishStatus()
        return await status()
    }

    /// What turning on with nothing configured allows (#967): Tailscale when this Mac has it, then the IPv4 subnet of each
    /// Wi-Fi/Ethernet address now (IPv6 prefixes rotate; nothing else is a LAN the person is on). The person gate resolves
    /// with it too, so the prompt names what would be turned on.
    nonisolated func defaultNetworks() -> [String] {
        let interfaces = listInterfaces()
        var networks = interfaces.contains { $0.kind == .tailscale } ? [RemoteNetwork.tailscale] : []
        for interface in interfaces where interface.kind == .wifi || interface.kind == .ethernet {
            guard !interface.address.contains(":"), let subnet = interface.subnet, !networks.contains(subnet) else { continue }
            networks.append(subnet)
        }
        return networks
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
    func recordListener(listening: [String], failure: String?, failures: [String: String] = [:], sequence: UInt64) async {
        guard sequence > listenerSequence else { return }
        listenerSequence = sequence
        self.listening = listening
        listenerFailure = failure
        listenerFailures = failures
        await publishStatus()
    }

    /// Ends the pending pairing (its device is told it expired) and refuses new ones, and `remote.configure` from now on.
    func shutdown() async {
        isShutDown = true
        routeNamesTask?.cancel()
        routeNamesTask = nil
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

    /// A paired device said hello as `kind` (#433): recorded, and the list published when it changed.
    func recordKind(_ kind: ClientKind, device id: String) async {
        if await devices.setKind(kind, id: id) { await publishDevices() }
    }

    func publishDevices() async {
        let (list, revision) = await deviceListing()
        await state.setDevices(list, revision: revision)
    }

    /// The paired devices with their live `connected` flags (read in the store's turn, see `DeviceStore.listing(connected:)`).
    private func deviceListing() async -> (devices: [Device], revision: Int) {
        let provider = connectedDevices.withLock { $0 }
        return await devices.listing(connected: { provider?() ?? [] })
    }
}

/// Holds what runs after a pairing or invitation notice (`RemoteService.publishStatus`), set once the service exists.
private final class StatusRelay: Sendable {
    private let action = Mutex<(@Sendable () async -> Void)?>(nil)

    func set(_ action: @escaping @Sendable () async -> Void) {
        self.action.withLock { $0 = action }
    }

    func fire() async {
        await action.withLock { $0 }?()
    }
}
