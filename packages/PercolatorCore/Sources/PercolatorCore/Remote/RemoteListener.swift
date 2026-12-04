import Foundation
import Network
import OSLog
import PercolatorProtocol
import Synchronization

/// The listening side `RemoteListener` drives: `WebSocketListener`, or a stand-in in tests.
protocol RemoteListening: AnyObject, Sendable {
    func start() async throws -> UInt16
    func stop()
    var accepted: AsyncStream<WebSocketTransport> { get }
    var stopped: AsyncStream<Void> { get }
}

extension WebSocketListener: RemoteListening {}

/// Runs remote access's listening side: one `WebSocketListener` per configured bind address (never all interfaces),
/// each with an accept pump that hands upgraded transports to `DaemonServer.adopt(kind: .remote)` (the Noise handshake
/// and the device gate run there). An address that can't bind, or whose listener dies after it was ready (an interface
/// went away), is reported in `remote.status` and rebound with backoff until it binds again or `stop()`. Nothing here
/// ever stops the local daemon.
actor RemoteListener {
    typealias MakeListener = @Sendable (String, UInt16) -> any RemoteListening

    private struct Endpoint {
        /// Tells this endpoint from one that replaced it at the same address (`reconfigure`): a bind, failure or
        /// retry of an endpoint that is gone does nothing.
        var generation: Int
        var listener: (any RemoteListening)?
        /// The listener whose `start()` is in flight (stopped by `stop()` so the attempt ends).
        var binding: (any RemoteListening)?
        var port: UInt16?
        var failure: String?
        var pump: Task<Void, Never>?
        var watcher: Task<Void, Never>?
        /// The pending or running bind (the first one, or a rebind after its backoff).
        var attempt: Task<Void, Never>?
        /// Consecutive failures, indexing `retryBackoff` (its last delay repeats).
        var failures = 0
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "remote")
    private var config: ResolvedRemote
    private let server: DaemonServer
    private let service: RemoteService
    private let makeListener: MakeListener
    private let retryBackoff: [Duration]
    /// Every bind asks for port 0 instead of `config.port` (#780: tests and `RemoteAnyPortSwitch` only, so a spawned
    /// daemon never gets a port picked for it). The configuration, and so `remote.status.port`, is unchanged.
    private let bindsAnyPort: Bool
    /// This Mac's interfaces (`InterfaceLister.list`, never virtual ones): what the allowed networks resolve against.
    private let listInterfaces: @Sendable () -> [RemoteInterface]
    /// The addresses to listen on, deduplicated: `bind` in config order, then the addresses inside `networks` in interface
    /// order; empty when remote access is off.
    private var addresses: [String]
    private var endpoints: [String: Endpoint] = [:]
    private var nextGeneration = 0
    private var started = false
    private var stopped = false
    /// `reconfigure` calls run one at a time, in arrival order.
    private var reconfiguring = false
    private var reconfigureWaiters: [CheckedContinuation<Void, Never>] = []
    /// Orders the snapshots `publish()` sends: the service drops one older than the last it recorded.
    private var publishSequence: UInt64 = 0
    private let tasks = TaskSet()

    init(
        config: ResolvedRemote, server: DaemonServer, service: RemoteService,
        makeListener: @escaping MakeListener = { WebSocketListener(host: $0, port: $1) },
        retryBackoff: [Duration] = [.seconds(1), .seconds(5), .seconds(30)], bindsAnyPort: Bool = false,
        listInterfaces: @escaping @Sendable () -> [RemoteInterface]
    ) {
        self.bindsAnyPort = bindsAnyPort
        self.listInterfaces = listInterfaces
        self.config = config
        self.server = server
        self.service = service
        self.makeListener = makeListener
        self.retryBackoff = retryBackoff.isEmpty ? [.seconds(30)] : retryBackoff
        addresses = Self.addresses(of: config, interfaces: config.networks.isEmpty ? [] : listInterfaces())
    }

    private static func addresses(of config: ResolvedRemote, interfaces: [RemoteInterface]) -> [String] {
        guard config.enabled else { return [] }
        var seen = Set<String>()
        let inNetworks = interfaces.filter { interface in
            interface.kind != .loopback && config.networks.contains { network in
                network == RemoteNetwork.tailscale ? interface.kind == .tailscale : RemoteNetwork.contains(network, address: interface.address)
            }
        }
        return (config.bind + inNetworks.map(\.address)).filter { seen.insert($0).inserted }
    }

    private func resolve(_ config: ResolvedRemote) -> [String] {
        Self.addresses(of: config, interfaces: config.enabled && !config.networks.isEmpty ? listInterfaces() : [])
    }

    /// Binds every address (returns once each has bound or failed). One that fails is recorded (and retried); the
    /// others keep going. Never throws; a second call does nothing.
    func start() async {
        guard !started, !stopped else { return }
        started = true
        addresses = resolve(config)
        await bindAll(addresses)
    }

    /// Creates an endpoint for each of `added`, publishes, binds them all and returns once each has bound or failed.
    private func bindAll(_ added: [String]) async {
        var generations: [String: Int] = [:]
        for address in added {
            let endpoint = newEndpoint()
            endpoints[address] = endpoint
            generations[address] = endpoint.generation
        }
        await publish()
        guard !stopped else { return }
        var attempts: [Task<Void, Never>] = []
        for address in added {
            // A reconfigure while this published may have removed or replaced the endpoint: its owner binds it then.
            guard let generation = generations[address], let endpoint = endpoints[address],
                  endpoint.generation == generation, endpoint.attempt == nil else { continue }
            let attempt = spawn { [weak self] in await self?.bind(address, generation: generation) }
            endpoints[address]?.attempt = attempt
            attempts.append(attempt)
        }
        for attempt in attempts { await attempt.value }
    }

    private func newEndpoint() -> Endpoint {
        nextGeneration += 1
        return Endpoint(generation: nextGeneration)
    }

    /// Applies a new configuration: the addresses no longer wanted (all of them when the port changed, or when remote
    /// access is off) are stopped, with their in-flight binds and pending rebinds, and their ports are free when this
    /// returns; their remote connections are closed. New addresses are bound (returns once each has bound or failed);
    /// kept ones are left alone. Before `start()` it only records the configuration; after `stop()` it does nothing.
    func reconfigure(_ new: ResolvedRemote) async {
        await apply(new, closesConnections: true)
    }

    /// The network changed (`RemoteNetworkWatcher`): the allowed networks are resolved again and only the difference is
    /// bound or stopped. Remote connections stay: one on an address that went away is already dead (its link ends).
    func networksChanged() async {
        await apply(nil, closesConnections: false)
    }

    /// `nil` keeps the configuration as it is when this call's turn comes (a reconfigure queued ahead may change it).
    private func apply(_ newConfig: ResolvedRemote?, closesConnections: Bool) async {
        await beginReconfiguring()
        defer { endReconfiguring() }
        guard !stopped else { return }
        let new = newConfig ?? config
        let wanted = resolve(new)
        let portChanged = new.port != config.port
        let removed = addresses.filter { portChanged || !wanted.contains($0) }
        config = new
        addresses = wanted
        guard started else { return }
        if !removed.isEmpty {
            var ending: [Task<Void, Never>] = []
            for address in removed {
                guard let endpoint = endpoints.removeValue(forKey: address) else { continue }
                endpoint.attempt?.cancel()
                endpoint.binding?.stop()
                endpoint.listener?.stop()
                // The attempt ends once its listener's start() does (freeing a port it bound late); the watcher once
                // the listener is cancelled and its port released; the pump once it adopted what was still buffered.
                ending += [endpoint.attempt, endpoint.watcher, endpoint.pump].compactMap { $0 }
            }
            for task in ending { await task.value }
            // Connections that came in on a removed address, adopted before its pump ended.
            if closesConnections { server.disconnectRemote(.remoteReconfigured) }
            await publish()
            guard !stopped else { return }
        }
        await bindAll(wanted.filter { endpoints[$0] == nil })
    }

    private func beginReconfiguring() async {
        guard reconfiguring else {
            reconfiguring = true
            return
        }
        await withCheckedContinuation { reconfigureWaiters.append($0) }
    }

    private func endReconfiguring() {
        if reconfigureWaiters.isEmpty {
            reconfiguring = false
        } else {
            reconfigureWaiters.removeFirst().resume()
        }
    }

    /// Stops every listener, in-flight bind and pending rebind, closes the live remote connections and frees the
    /// ports; returns once every task it ran has ended. Final.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        for endpoint in endpoints.values {
            endpoint.attempt?.cancel()
            // An in-flight `start()` ends (cancelled) once its listener stops; the attempt then stops nothing more.
            endpoint.binding?.stop()
            // Stopping the listener finishes `accepted` (its pump adopts what is still buffered and ends) and, once
            // the listener is cancelled and its port released, `stopped` (its watcher ends without a yield).
            endpoint.listener?.stop()
        }
        endpoints.removeAll()
        // Every task this listener ran ends now: nothing new starts once `stopped` is set.
        while let task = tasks.any { await task.value }
        await service.listenerStopped()
        server.disconnectRemote()
        await publish()
    }

    /// What `remote.status` answers.
    var status: RemoteStatus {
        get async { await service.status() }
    }

    /// The ports bound now, in config order (for tests; port 0 picks one per address).
    var boundPorts: [UInt16] {
        addresses.compactMap { endpoints[$0]?.port }
    }

    /// Tasks this listener started that haven't ended (binds, rebinds, pumps, watchers); for tests.
    nonisolated var liveTaskCount: Int { tasks.count }

    // MARK: - Binding

    /// Runs `body` as an unstructured task, tracked (`liveTaskCount`, awaited by `stop()`) until it ends.
    private func spawn(_ body: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let tasks = tasks
        let id = tasks.nextID()
        let task = Task {
            defer { tasks.finished(id) }
            await body()
        }
        tasks.insert(task, id: id)
        return task
    }

    /// Whether `address`'s endpoint is still the one of `generation` (not removed or replaced by `reconfigure`).
    private func isCurrent(_ address: String, _ generation: Int) -> Bool {
        endpoints[address]?.generation == generation
    }

    private func bind(_ address: String, generation: Int) async {
        guard !stopped, !Task.isCancelled, isCurrent(address, generation) else { return }
        let requestedPort = bindsAnyPort ? 0 : config.port
        let listener = makeListener(address, requestedPort)
        endpoints[address]?.binding = listener
        let port: UInt16
        do {
            port = try await listener.start()
        } catch {
            listener.stop()
            guard !stopped, isCurrent(address, generation) else { return }
            endpoints[address]?.binding = nil
            await failed(
                address, generation: generation,
                "cannot listen on \(Self.display(address, requestedPort)): \(Self.reason(error))"
            )
            return
        }
        // stop() ran, or reconfigure() removed this address, while it was binding: either awaits this attempt, so the
        // port is free when it returns.
        guard !stopped, isCurrent(address, generation) else {
            listener.stop()
            // Until it is cancelled (port released). Its own task: this attempt is cancelled, and a cancelled
            // iteration would end at once.
            let stoppedStream = listener.stopped
            await Task { for await _ in stoppedStream {} }.value
            return
        }
        let server = server
        let pump = spawn {
            for await transport in listener.accepted {
                server.adopt(transport, kind: .remote(source: transport.remoteAddress ?? "unknown"))
            }
        }
        let id = ObjectIdentifier(listener)
        let watcher = spawn { [weak self] in
            var ended = false
            for await _ in listener.stopped { ended = true }
            if ended { await self?.listenerEnded(address, id: id) }
        }
        let recovered = endpoints[address]?.failure != nil
        endpoints[address] = Endpoint(
            generation: generation, listener: listener, port: port, pump: pump, watcher: watcher,
            attempt: endpoints[address]?.attempt
        )
        if recovered {
            Self.logger.notice("remote listener on \(Self.display(address, port), privacy: .public) recovered")
        }
        await publish()
    }

    /// A bind error as Settings shows it: the system's lowercased words for a POSIX code ("address already in use"),
    /// else the error's description.
    static func reason(_ error: any Error) -> String {
        let code: Int32? = switch error {
        case NWError.posix(let posix): posix.rawValue
        case let posix as POSIXError: posix.code.rawValue
        default: nil
        }
        guard let code else { return error.localizedDescription }
        return String(cString: strerror(code)).lowercased()
    }

    /// The listener for `address` ended after it was ready (failed, or its address went away).
    private func listenerEnded(_ address: String, id: ObjectIdentifier) async {
        guard !stopped, let endpoint = endpoints[address], let listener = endpoint.listener,
              ObjectIdentifier(listener) == id else { return }
        // Its pump ends once it has adopted what `accepted` still buffers.
        await failed(
            address, generation: endpoint.generation,
            "listener on \(Self.display(address, endpoint.port ?? config.port)) stopped unexpectedly"
        )
    }

    /// Records the failure and schedules the next attempt (of the same endpoint).
    private func failed(_ address: String, generation: Int, _ message: String) async {
        guard !stopped, var endpoint = endpoints[address], endpoint.generation == generation else { return }
        let delay = retryBackoff[min(endpoint.failures, retryBackoff.count - 1)]
        Self.logger.error("remote: \(message, privacy: .public); retrying in \(delay, privacy: .public)")
        endpoint.listener = nil
        endpoint.binding = nil
        endpoint.port = nil
        endpoint.pump = nil
        endpoint.watcher = nil
        endpoint.failure = message
        endpoint.failures += 1
        // Never two pending attempts for one address (when the attempt failing is this one, it is ending anyway).
        endpoint.attempt?.cancel()
        endpoint.attempt = spawn { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.bind(address, generation: generation)
        }
        endpoints[address] = endpoint
        await publish()
    }

    /// Pushes the bound addresses and current failures (joined, and per bind address) to the service
    /// (`remote.status`). Snapshots are numbered: one that reaches the service after a newer one is dropped.
    private func publish() async {
        var listening: [String] = []
        var failures: [String] = []
        var byAddress: [String: String] = [:]
        for address in addresses {
            guard let endpoint = endpoints[address] else { continue }
            if let port = endpoint.port { listening.append(Self.display(address, port)) }
            if let failure = endpoint.failure {
                failures.append(failure)
                byAddress[address] = failure
            }
        }
        publishSequence += 1
        await service.recordListener(
            listening: listening, failure: failures.isEmpty ? nil : failures.joined(separator: "; "), failures: byAddress,
            sequence: publishSequence
        )
    }

    private static func display(_ address: String, _ port: UInt16) -> String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }
}

/// The tasks a `RemoteListener` runs, each removed when it ends.
private final class TaskSet: Sendable {
    private struct State {
        var next = 0
        var running: [Int: Task<Void, Never>] = [:]
        /// Ended before `insert` registered them.
        var ended: Set<Int> = []
    }

    private let state = Mutex(State())

    var count: Int { state.withLock { $0.running.count } }
    /// Any task still running.
    var any: Task<Void, Never>? { state.withLock { $0.running.values.first } }

    func nextID() -> Int { state.withLock { $0.next += 1; return $0.next } }

    func insert(_ task: Task<Void, Never>, id: Int) {
        state.withLock { if $0.ended.remove(id) == nil { $0.running[id] = task } }
    }

    func finished(_ id: Int) {
        state.withLock { if $0.running.removeValue(forKey: id) == nil { $0.ended.insert(id) } }
    }
}
