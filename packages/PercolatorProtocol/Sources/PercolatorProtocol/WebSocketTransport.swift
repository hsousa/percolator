import Foundation
import Network
import Synchronization

public enum WebSocketTransportError: Error, Equatable, Sendable {
    /// The peer sent a message that is not binary (text, or an unknown opcode).
    case unexpectedOpcode
}

/// A WebSocket connection speaking Percolator frames: one frame per binary message (tag byte + payload).
/// All NWConnection callbacks run on `queue`.
public final class WebSocketTransport: FrameTransport, @unchecked Sendable {
    private enum Phase {
        case idle
        case starting
        case ready
        case failed(any Error)
    }

    private struct State {
        var phase = Phase.idle
        var waiters: [CheckedContinuation<Void, any Error>] = []
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.websocket-transport")
    private let state = Mutex(State())
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    public let frames: AsyncThrowingStream<Frame, any Error>

    public init(_ connection: NWConnection, frameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        precondition(frameCapacity > 0, "frameCapacity must be positive")
        self.connection = connection
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(frameCapacity))
        self.frames = stream
        self.continuation = continuation
        // The consumer dropped or cancelled its iteration (or the transport finished it): release the socket.
        // Captures the connection only, never `self`.
        continuation.onTermination = { _ in connection.cancel() }
    }

    /// Parameters for a WS listener or dialer: `tcp` or `tls` with the WebSocket framer on top.
    /// `headers` are added to the upgrade request (client side only).
    public static func parameters(tls: Bool, headers: [String: String]) -> NWParameters {
        let ws = NWProtocolWebSocket.Options(.version13)
        ws.autoReplyPing = true
        ws.maximumMessageSize = FrameCodec.maxFrameLength
        if !headers.isEmpty {
            ws.setAdditionalHeaders(headers.map { ($0.key, $0.value) })
        }
        let params: NWParameters = tls ? .tls : .tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return params
    }

    /// Dials `ws://` or `wss://`; `headers` are added to the upgrade request. Returns a started transport.
    public static func connect(url: URL, headers: [String: String] = [:]) async throws -> WebSocketTransport {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw URLError(.unsupportedURL)
        }
        let connection = NWConnection(to: .url(url), using: parameters(tls: scheme == "wss", headers: headers))
        let transport = WebSocketTransport(connection)
        try await transport.start()
        return transport
    }

    /// Starts the connection and waits until it is ready. Safe to call again (or on an accepted connection
    /// that is already ready): later calls wait for the same outcome.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            enum Action { case resume, fail(any Error), begin, wait }
            let action = state.withLock { state -> Action in
                switch state.phase {
                case .ready: return .resume
                case .failed(let error): return .fail(error)
                case .starting:
                    state.waiters.append(ready)
                    return .wait
                case .idle:
                    state.phase = .starting
                    state.waiters.append(ready)
                    return .begin
                }
            }
            switch action {
            case .resume: ready.resume()
            case .fail(let error): ready.resume(throwing: error)
            case .wait: break
            case .begin:
                connection.stateUpdateHandler = { [weak self] newState in self?.handle(newState) }
                connection.start(queue: queue)
            }
        }
    }

    public func send(_ frame: Frame) async throws {
        let body = try FrameCodec.encodeBody(frame)
        let context = NWConnection.ContentContext(
            identifier: "percolator-frame",
            metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]
        )
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: body, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    public func cancel() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            if case .failed = state.phase {} else { state.phase = .failed(CancellationError()) }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(throwing: CancellationError()) }
        continuation.finish()
        connection.cancel()
    }

    private func settle(_ result: Result<Void, any Error>) {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            switch result {
            case .success:
                if case .starting = state.phase { state.phase = .ready }
            case .failure(let error):
                // Terminal whatever the phase: a ready transport whose socket later dies must not start() as ready.
                if case .failed = state.phase {} else { state.phase = .failed(error) }
            }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(with: result) }
    }

    private func handle(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            let first = state.withLock { state -> Bool in
                if case .starting = state.phase { return true }
                return false
            }
            settle(.success(()))
            if first { receiveNext() }
        case .waiting(let error):
            // Fail fast: an unreachable host throws instead of hanging (retry is the client's reconnect loop).
            settle(.failure(error))
            continuation.finish(throwing: error)
            connection.cancel()
        case .failed(let error):
            settle(.failure(error))
            continuation.finish(throwing: error)
            connection.cancel()
        case .cancelled:
            settle(.failure(CancellationError()))
            continuation.finish()
        default:
            break
        }
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, context, isComplete, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .binary:
                do {
                    let frame = try FrameCodec.decodeBody(data ?? Data())
                    if case .dropped = self.continuation.yield(frame) {
                        throw FramedConnectionError.receiveBufferOverflow
                    }
                } catch {
                    self.continuation.finish(throwing: error)
                    self.connection.cancel()
                    return
                }
            case .close:
                self.continuation.finish()
                self.connection.cancel()
                return
            case .ping, .pong:
                // Control frames carry no Percolator data (Network answers pings itself); keep receiving.
                break
            case .some:
                self.continuation.finish(throwing: WebSocketTransportError.unexpectedOpcode)
                self.connection.cancel()
                return
            case nil:
                if let error {
                    self.continuation.finish(throwing: error)
                    self.connection.cancel()
                    return
                }
                if isComplete {
                    self.continuation.finish()
                    self.connection.cancel()
                    return
                }
            }
            if let error {
                self.continuation.finish(throwing: error)
                self.connection.cancel()
                return
            }
            self.receiveNext()
        }
    }
}
