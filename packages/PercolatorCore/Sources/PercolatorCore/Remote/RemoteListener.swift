import Foundation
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
    private let config: ResolvedRemote
    private let server: DaemonServer
    private let service: RemoteService
    private let makeListener: MakeListener
    private let retryBackoff: [Duration]
    /// The configured addresses, deduplicated, in config order.
    private let addresses: [String]
    private var endpoints: [String: Endpoint] = [:]
    private var started = false
    private var stopped = false
    /// Orders the snapshots `publish()` sends: the service drops one older than the last it recorded.
    private var publishSequence: UInt64 = 0
    private let tasks = TaskSet()

    init(
        config: ResolvedRemote, server: DaemonServer, service: RemoteService,
        makeListener: @escaping MakeListener = { WebSocketListener(host: $0, port: $1) },
        retryBackoff: [Duration] = [.seconds(1), .seconds(5), .seconds(30)]
    ) {
        self.config = config
        self.server = server
        self.service = service
        self.makeListener = makeListener
        self.retryBackoff = retryBackoff.isEmpty ? [.seconds(30)] : retryBackoff
        var seen = Set<String>()
        addresses = config.bind.filter { seen.insert($0).inserted }
    }

    /// Binds every address (returns once each has bound or failed). One that fails is recorded (and retried); the
    /// others keep going. Never throws; a second call does nothing.
    func start() async {
        guard !started, !stopped else { return }
        started = true
        for address in addresses { endpoints[address] = Endpoint() }
        await publish()
        var attempts: [Task<Void, Never>] = []
        for address in addresses {
            let attempt = spawn { [weak self] in await self?.bind(address) }
            endpoints[address]?.attempt = attempt
            attempts.append(attempt)
        }
        for attempt in attempts { await attempt.value }
    }

    /// Stops every listener, in-flight bind and pending rebind, closes the live remote connections and frees the
    /// ports; returns once every task it ran has ended. Final.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        for address in addresses {
            guard let endpoint = endpoints[address] else { continue }
            endpoint.attempt?.cancel()
            // An in-flight `start()` ends (cancelled) once its listener stops; the attempt then stops nothing more.
            endpoint.binding?.stop()
            // Stopping the listener finishes `accepted` (its pump adopts what is still buffered and ends) and, once
            // the listener is cancelled and its port released, `stopped` (its watcher ends without a yield).
            endpoint.listener?.stop()
            endpoints[address] = Endpoint()
        }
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

    private func bind(_ address: String) async {
        guard !stopped, !Task.isCancelled, endpoints[address] != nil else { return }
        let listener = makeListener(address, config.port)
        endpoints[address]?.binding = listener
        let port: UInt16
        do {
            port = try await listener.start()
        } catch {
            listener.stop()
            guard !stopped else { return }
            endpoints[address]?.binding = nil
            await failed(address, "cannot listen on \(Self.display(address, config.port)): \(String(describing: error))")
            return
        }
        // stop() ran while this address was binding: it awaits this attempt, so the port is free when it returns.
        guard !stopped else {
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
            listener: listener, port: port, pump: pump, watcher: watcher, attempt: endpoints[address]?.attempt
        )
        if recovered {
            Self.logger.notice("remote listener on \(Self.display(address, port), privacy: .public) recovered")
        }
        await publish()
    }

    /// The listener for `address` ended after it was ready (failed, or its address went away).
    private func listenerEnded(_ address: String, id: ObjectIdentifier) async {
        guard !stopped, let endpoint = endpoints[address], let listener = endpoint.listener,
              ObjectIdentifier(listener) == id else { return }
        // Its pump ends once it has adopted what `accepted` still buffers.
        await failed(address, "listener on \(Self.display(address, endpoint.port ?? config.port)) stopped unexpectedly")
    }

    /// Records the failure and schedules the next attempt.
    private func failed(_ address: String, _ message: String) async {
        guard !stopped, var endpoint = endpoints[address] else { return }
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
            await self?.bind(address)
        }
        endpoints[address] = endpoint
        await publish()
    }

    /// Pushes the bound addresses and current failures to the service (`remote.status`). Snapshots are numbered:
    /// one that reaches the service after a newer one is dropped.
    private func publish() async {
        var listening: [String] = []
        var failures: [String] = []
        for address in addresses {
            guard let endpoint = endpoints[address] else { continue }
            if let port = endpoint.port { listening.append(Self.display(address, port)) }
            if let failure = endpoint.failure { failures.append(failure) }
        }
        publishSequence += 1
        await service.recordListener(
            listening: listening, failure: failures.isEmpty ? nil : failures.joined(separator: "; "), sequence: publishSequence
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
