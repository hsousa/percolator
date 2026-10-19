import Foundation
import Network
import Synchronization

/// Accepts WebSocket connections on one address. Accepted transports are handed over un-started:
/// the consumer calls `start()` (as `DaemonServer.adopt` does).
///
/// If the underlying listener fails after it was ready, `accepted` finishes silently (no error is surfaced);
/// whoever wires this into the daemon (#155) must watch for `accepted` ending without `stop()` having been called.
public final class WebSocketListener: @unchecked Sendable {
    /// Connections beyond this many unconsumed ones are cancelled.
    public static let acceptBacklog = 64

    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "percolator.websocket-listener")
    private let listener = Mutex<NWListener?>(nil)
    private let started = Mutex(false)
    private let continuation: AsyncStream<WebSocketTransport>.Continuation
    public let accepted: AsyncStream<WebSocketTransport>
    private let stoppedContinuation: AsyncStream<Void>.Continuation
    /// Finishes once the underlying listener reached `.cancelled` (no new dials are accepted after that).
    let stopped: AsyncStream<Void>

    /// `host` is the address to bind (never implicit all-interfaces). Port 0 picks a free one.
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
        let (stream, continuation) = AsyncStream.makeStream(of: WebSocketTransport.self, bufferingPolicy: .bufferingNewest(Self.acceptBacklog))
        self.accepted = stream
        self.continuation = continuation
        (stopped, stoppedContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Starts listening and returns the bound port.
    public func start() async throws -> UInt16 {
        guard !host.isEmpty else { throw WebSocketListenerError.emptyHost }
        guard started.withLock({ let was = $0; $0 = true; return !was }) else { throw WebSocketListenerError.alreadyStarted }
        let params = WebSocketTransport.parameters(tls: false, headers: [:])
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: params)
        self.listener.withLock { $0 = listener }
        let continuation = continuation
        let stoppedContinuation = stoppedContinuation
        listener.newConnectionHandler = { connection in
            let transport = WebSocketTransport(connection)
            switch continuation.yield(transport) {
            case .enqueued: break
            case .dropped(let evicted):
                // `.bufferingNewest`: the new transport is queued, the oldest unconsumed one was evicted.
                evicted.cancel()
            case .terminated: connection.cancel()
            @unknown default: connection.cancel()
            }
        }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() {
                        if let bound = listener.port?.rawValue {
                            done.resume(returning: bound)
                        } else {
                            done.resume(throwing: WebSocketListenerError.noBoundPort)
                            listener.cancel()
                        }
                    }
                case .waiting(let error):
                    if once.claim() {
                        done.resume(throwing: error)
                        listener.cancel()
                    }
                case .failed(let error):
                    if once.claim() { done.resume(throwing: error) }
                    continuation.finish()
                    listener.cancel()
                case .cancelled:
                    if once.claim() { done.resume(throwing: CancellationError()) }
                    continuation.finish()
                    stoppedContinuation.finish()
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Stops listening. Connections still buffered in `accepted` go either to this method's drain or to a
    /// consumer that is still iterating, so stop the accept pump first to leave the cleanup to `stop()`.
    public func stop() {
        listener.withLock { $0 }?.cancel()
        continuation.finish()
        // Unconsumed connections would otherwise stay open (un-started) until their peers give up.
        let accepted = accepted
        Task { for await transport in accepted { transport.cancel() } }
    }
}

public enum WebSocketListenerError: Error, Equatable, Sendable {
    case emptyHost
    case noBoundPort
    case alreadyStarted
}
