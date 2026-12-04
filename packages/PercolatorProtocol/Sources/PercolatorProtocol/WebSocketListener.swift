import Foundation
import Network
import Synchronization

/// Accepts WebSocket connections on one address. The listener runs each connection's upgrade itself and hands
/// over only upgraded transports (already started; `start()` on them returns at once, as `DaemonServer.adopt`
/// calls it). An upgrade carrying an `Origin` header is refused (a browser page can't hijack the socket), and a
/// connection that hasn't upgraded within `upgradeTimeout` is cancelled.
///
/// Accepted transports cap messages at `WebSocketTransport.maxHandshakeMessageSize` (1025 bytes) until a
/// `SecureTransport` on top of them completes its handshake; a plain accepted transport stays limited for good.
/// Only `SecureTransport` consumers should use `accepted` for real traffic.
///
/// If the underlying listener fails or is cancelled after it was ready without `stop()`, `accepted` finishes and
/// `stopped` yields once; whoever runs the listener watches `stopped` to rebind.
public final class WebSocketListener: @unchecked Sendable {
    /// Connections beyond this many unconsumed upgraded ones are cancelled (the oldest first).
    public static let acceptBacklog = 64
    /// Connections beyond this many still upgrading are cancelled on arrival.
    public static let maxPendingUpgrades = 64
    /// Default for `maxPendingUpgradesPerSource`: one address can't hold more than this many upgrades open, so a
    /// single host parking idle TCP connections can't fill `maxPendingUpgrades` for everyone else.
    public static let defaultMaxPendingUpgradesPerSource = 4

    /// Response header carrying the upgrade verdict back to `upgrade` (sent to the peer too; it carries nothing secret).
    private static let verdictHeader = "X-Percolator-Upgrade"
    private static let accepted = "accepted"

    private struct State {
        var listener: NWListener?
        var started = false
        var stopRequested = false
        var ready = false
        /// Connections still upgrading, with their source's rate key (`""` when unknown). Leaving this map is what
        /// frees both the global and the per-source slot, on every path (upgraded, rejected, failed, timed out, stop).
        var pending: [ObjectIdentifier: (transport: WebSocketTransport, source: String)] = [:]
        var rejectedUpgrades = 0
    }

    private let host: String
    private let port: UInt16
    /// How long an accepted TCP connection may take to complete the WebSocket upgrade.
    public let upgradeTimeout: Duration
    /// How many connections from one source (`PeerAddress.rateKey`: IPv6 by /64) may be upgrading at once; more are
    /// cancelled on arrival.
    public let maxPendingUpgradesPerSource: Int
    /// Times `upgradeTimeout` (tests inject a `ManualClock`).
    private let clock: any Clock<Duration>
    private let queue = DispatchQueue(label: "percolator.websocket-listener")
    private let state = Mutex(State())
    private let continuation: AsyncStream<WebSocketTransport>.Continuation
    public let accepted: AsyncStream<WebSocketTransport>
    private let stoppedContinuation: AsyncStream<Void>.Continuation
    /// Yields once, then finishes, when the listener ended after it was ready without a call to `stop()`
    /// (failed or cancelled by the system). After `stop()`, or a `start()` that threw, it finishes without yielding.
    public let stopped: AsyncStream<Void>

    /// `host` is the address to bind (never implicit all-interfaces). Port 0 picks a free one.
    public init(
        host: String,
        port: UInt16,
        upgradeTimeout: Duration = .seconds(10),
        maxPendingUpgradesPerSource: Int = WebSocketListener.defaultMaxPendingUpgradesPerSource,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        precondition(maxPendingUpgradesPerSource > 0, "maxPendingUpgradesPerSource must be positive")
        self.host = host
        self.port = port
        self.upgradeTimeout = upgradeTimeout
        self.maxPendingUpgradesPerSource = maxPendingUpgradesPerSource
        self.clock = clock
        let (stream, continuation) = AsyncStream.makeStream(of: WebSocketTransport.self, bufferingPolicy: .bufferingNewest(Self.acceptBacklog))
        self.accepted = stream
        self.continuation = continuation
        (stopped, stoppedContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Upgrade requests refused so far (an `Origin` header).
    public var rejectedUpgrades: Int { state.withLock { $0.rejectedUpgrades } }

    /// Connections still upgrading (tests poll it).
    var pendingUpgradeCount: Int { state.withLock { $0.pending.count } }

    /// Starts listening and returns the bound port.
    public func start() async throws -> UInt16 {
        guard !host.isEmpty else { throw WebSocketListenerError.emptyHost }
        guard state.withLock({ let was = $0.started; $0.started = true; return !was }) else { throw WebSocketListenerError.alreadyStarted }
        let params = WebSocketTransport.parameters(tls: false, headers: [:])
        if let ws = params.defaultProtocolStack.applicationProtocols.first as? NWProtocolWebSocket.Options {
            ws.setClientRequestHandler(queue) { [weak self] _, headers in
                // Browsers always send `Origin`; Percolator clients never do. A rejected upgrade still turns the
                // server side `.ready` (the peer sees the refusal), so the response carries a verdict header that
                // `upgrade` reads back from the connection's metadata.
                guard headers.contains(where: { $0.0.lowercased() == "origin" }) else {
                    return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil, additionalHeaders: [(Self.verdictHeader, Self.accepted)])
                }
                self?.state.withLock { $0.rejectedUpgrades += 1 }
                return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil, additionalHeaders: [(Self.verdictHeader, "rejected")])
            }
        }
        // Remote access binds one port on several addresses (#967): without reuse Network.framework refuses every one
        // after the first (EADDRINUSE, any family). The same address and port twice is still refused.
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.upgrade(WebSocketTransport(connection, accepted: true))
        }
        let continuation = continuation
        let stoppedContinuation = stoppedContinuation
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() {
                        if let bound = listener.port?.rawValue {
                            self?.state.withLock { $0.ready = true }
                            done.resume(returning: bound)
                        } else {
                            done.resume(throwing: WebSocketListenerError.noBoundPort)
                            listener.cancel()
                        }
                    }
                case .waiting(let error):
                    // Before ready: start failed. After ready (a bound address went away, e.g. VPN down): the
                    // listener is dead for our purposes, so cancel it into the unexpected-cancel path.
                    if once.claim() { done.resume(throwing: error) }
                    listener.cancel()
                case .failed(let error):
                    if once.claim() { done.resume(throwing: error) }
                    continuation.finish()
                    listener.cancel()
                case .cancelled:
                    if once.claim() { done.resume(throwing: CancellationError()) }
                    continuation.finish()
                    let unexpected = self?.state.withLock { $0.ready && !$0.stopRequested } ?? false
                    if unexpected { stoppedContinuation.yield(()) }
                    stoppedContinuation.finish()
                default:
                    break
                }
            }
            // Published and started under the lock: a `stop()` either comes first (nothing binds) or finds the
            // started listener and cancels it (the `.cancelled` path above), never a listener it can't see yet.
            let queue = queue
            let started = state.withLock { state -> Bool in
                guard !state.stopRequested else { return false }
                state.listener = listener
                listener.start(queue: queue)
                return true
            }
            if !started, once.claim() {
                done.resume(throwing: CancellationError())
                stoppedContinuation.finish()
            }
        }
    }

    /// Stops listening. Connections still upgrading are cancelled; those buffered in `accepted` go either to this
    /// method's drain or to a consumer that is still iterating, so stop the accept pump first to leave the
    /// cleanup to `stop()`.
    public func stop() {
        let (listener, pending) = state.withLock { state -> (NWListener?, [WebSocketTransport]) in
            state.stopRequested = true
            defer { state.pending = [:] }
            return (state.listener, state.pending.values.map(\.transport))
        }
        listener?.cancel()
        continuation.finish()
        for transport in pending { transport.cancel() }
        // Unconsumed connections would otherwise stay open until their peers give up.
        let accepted = accepted
        Task { for await transport in accepted { transport.cancel() } }
    }

    /// Runs the upgrade (bounded by `upgradeTimeout`), then queues the transport in `accepted`.
    private func upgrade(_ transport: WebSocketTransport) {
        let key = ObjectIdentifier(transport)
        // Per-source slots group IPv6 peers by /64 (ADR 0007).
        let source = PeerAddress.rateKey(transport.remoteAddress ?? "")
        let perSource = maxPendingUpgradesPerSource
        let admitted = state.withLock { state -> Bool in
            guard !state.stopRequested, state.pending.count < Self.maxPendingUpgrades else { return false }
            guard state.pending.values.count(where: { $0.source == source }) < perSource else { return false }
            state.pending[key] = (transport, source)
            return true
        }
        guard admitted else { transport.cancel(); return }
        let timer = Task { [weak self, upgradeTimeout, clock] in
            try? await clock.sleep(for: upgradeTimeout)
            guard !Task.isCancelled else { return }
            // Only a connection still pending is the timer's to cancel; one already handed to `accepted` isn't.
            let owned = self?.state.withLock { $0.pending.removeValue(forKey: key) != nil } ?? false
            if owned { transport.cancel() }
        }
        let continuation = continuation
        Task { [weak self] in
            defer {
                timer.cancel()
                self?.state.withLock { _ = $0.pending.removeValue(forKey: key) }
            }
            do {
                try await transport.start()
            } catch {
                transport.cancel()
                return
            }
            // Fail closed: only a response this listener marked accepted is served.
            guard transport.upgradeResponseHeader(Self.verdictHeader) == Self.accepted else {
                transport.cancel()
                return
            }
            // Leave `pending` before handing over, so the timer and `stop()` can no longer cancel it.
            let claimed = self?.state.withLock { $0.pending.removeValue(forKey: key) != nil } ?? false
            guard claimed else { transport.cancel(); return }
            switch continuation.yield(transport) {
            case .enqueued: break
            case .dropped(let evicted):
                // `.bufferingNewest`: the new transport is queued, the oldest unconsumed one was evicted.
                evicted.cancel()
            case .terminated: transport.cancel()
            @unknown default: transport.cancel()
            }
        }
    }

    // MARK: - Testing

    /// Tests only: cancels the underlying listener as a system failure would (without `stop()`).
    func cancelListenerForTesting() {
        state.withLock { $0.listener }?.cancel()
    }

    /// Tests only: delivers a `.waiting` state to the listener's state handler, as a vanished interface address would.
    func simulateWaitingForTesting() {
        let listener = state.withLock { $0.listener }
        listener?.stateUpdateHandler?(.waiting(.posix(.ENETDOWN)))
    }
}

public enum WebSocketListenerError: Error, Equatable, Sendable {
    case emptyHost
    case noBoundPort
    case alreadyStarted
}
