import Foundation
import Network
import Synchronization

public enum WebSocketTransportError: Error, Equatable, Sendable {
    /// The peer sent a message that is not binary (text, or an unknown opcode).
    case unexpectedOpcode
    /// Before the handshake on top of an accepted connection completed, the peer sent a message over
    /// `WebSocketTransport.maxHandshakeMessageSize` bytes (the count read so far).
    case handshakeMessageTooLarge(Int)
    /// Past the handshake but before `admit()`, the peer sent a message over
    /// `WebSocketTransport.maxUnadmittedMessageSize` bytes (the count read so far).
    case unadmittedMessageTooLarge(Int)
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

    /// How an accepted connection's messages are capped: `handshake` until the handshake on top completes, then
    /// `unadmitted` until `admit()` (#525); dialled connections and admitted ones are `none`.
    enum Cap {
        case handshake
        case unadmitted
        case none

        /// Largest message, nil when uncapped.
        var maxMessageSize: Int? {
            switch self {
            case .handshake: WebSocketTransport.maxHandshakeMessageSize
            case .unadmitted: WebSocketTransport.maxUnadmittedMessageSize
            case .none: nil
            }
        }
    }

    private struct State {
        var phase = Phase.idle
        var waiters: [CheckedContinuation<Void, any Error>] = []
        var cap = Cap.none
        /// Frames yielded but not yet read, while capped (`maxUnadmittedBufferedBytes`).
        var unread = UnreadBytes()
        /// Messages the handshake reads (`beginHandshake`); after that many, receiving pauses until it completes.
        var handshakeMessages: Int?
        var receivedMessages = 0
        var paused = false
    }

    /// Largest message an accepted connection takes before the handshake on top of it completes: a tag byte
    /// plus `SecureTransport.maxHandshakeMessageLength`. Network's `maximumMessageSize` can't change on a live
    /// connection, so this is enforced while receiving (in chunks, so nothing larger is ever buffered).
    public static let maxHandshakeMessageSize = 1 + SecureTransport.maxHandshakeMessageLength
    /// Largest message an accepted connection takes past the handshake until `admit()` (#525): one sealed frame of
    /// `SecureTransport.maxUnadmittedPayloadLength` (tag byte + inner tag byte + payload + AEAD tag).
    public static let maxUnadmittedMessageSize = 1 + 1 + SecureTransport.maxUnadmittedPayloadLength + CipherState.tagLength
    /// Bytes of frames yielded but not yet read an accepted connection may hold until `admit()` (#525): past it the
    /// transport ends with `receiveBufferOverflow`, so a peer flooding a stalled consumer can't grow the buffer.
    public static let maxUnadmittedBufferedBytes = 256 * 1024

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.websocket-transport")
    private let state = Mutex(State())
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    private let frameCapacity: Int
    private let accepted: Bool
    public let frames: AsyncThrowingStream<Frame, any Error>
    /// The peer's IP address (no port) for a connection a `WebSocketListener` accepted; nil for dialled ones.
    public let remoteAddress: String?

    public convenience init(_ connection: NWConnection, frameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        self.init(connection, accepted: false, frameCapacity: frameCapacity)
    }

    /// `accepted`: the listener side, which records `remoteAddress` and caps messages until a handshake completes.
    init(_ connection: NWConnection, accepted: Bool, frameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        precondition(frameCapacity > 0, "frameCapacity must be positive")
        self.connection = connection
        self.remoteAddress = accepted ? Self.address(of: connection.endpoint) : nil
        self.frameCapacity = frameCapacity
        self.accepted = accepted
        if accepted { state.withLock { $0.cap = .handshake } }
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(frameCapacity))
        self.frames = stream
        self.continuation = continuation
        // The consumer dropped or cancelled its iteration (or the transport finished it): release the socket.
        // Captures the connection only, never `self`.
        continuation.onTermination = { _ in connection.cancel() }
    }

    private static func address(of endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address):
            // Drop the interface scope ("fe80::1%en0"): the address alone identifies the peer.
            return String("\(address)".split(separator: "%", maxSplits: 1).first ?? "")
        case .name(let name, _): return name
        @unknown default: return nil
        }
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

    /// Parameters `connect` dials `url` with (`wss` = TLS): a loopback host's local endpoint pinned (`LoopbackSource`).
    /// Raw `NWConnection`s to a WebSocket URL (tests) use these too.
    public static func dialParameters(url: URL, headers: [String: String]) -> NWParameters {
        let params = parameters(tls: url.scheme?.lowercased() == "wss", headers: headers)
        if let host = url.host(percentEncoded: false) { LoopbackSource.pin(params, forHost: host) }
        return params
    }

    /// Dials `ws://` or `wss://`; `headers` are added to the upgrade request. Returns a started transport.
    public static func connect(url: URL, headers: [String: String] = [:]) async throws -> WebSocketTransport {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw URLError(.unsupportedURL)
        }
        let connection = NWConnection(to: .url(url), using: dialParameters(url: url, headers: headers))
        let transport = WebSocketTransport(connection)
        try await transport.start()
        // Ready just as the dial was cancelled: nobody takes the transport, so close it here.
        if Task.isCancelled {
            transport.cancel()
            throw CancellationError()
        }
        return transport
    }

    /// Starts the connection and waits until it is ready. Safe to call again (or on an accepted connection
    /// that is already ready): later calls wait for the same outcome. Cancelling a caller's task before the
    /// connection is ready cancels the connection (every waiter throws `CancellationError`); a ready one is kept.
    public func start() async throws {
        try await withTaskCancellationHandler {
            try await waitUntilReady()
        } onCancel: {
            cancel(unlessReady: true)
        }
    }

    private func waitUntilReady() async throws {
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
        cancel(unlessReady: false)
    }

    /// `unlessReady`: leaves a ready connection alone (decided atomically with the phase change).
    private func cancel(unlessReady: Bool) {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, any Error>]? in
            if unlessReady, case .ready = state.phase { return nil }
            if case .failed = state.phase {} else { state.phase = .failed(CancellationError()) }
            defer { state.waiters = [] }
            return state.waiters
        }
        guard let waiters else { return }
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
            end(throwing: error)
        case .failed(let error):
            end(throwing: error)
        case .cancelled:
            settle(.failure(CancellationError()))
            continuation.finish()
        default:
            break
        }
    }

    private enum ReceiveMode { case full, limited, pause }

    private func receiveNext() {
        let mode = state.withLock { state -> ReceiveMode in
            if case .none = state.cap { return .full }
            if case .handshake = state.cap, let count = state.handshakeMessages, state.receivedMessages >= count {
                state.paused = true
                return .pause
            }
            return .limited
        }
        switch mode {
        case .full:
            connection.receiveMessage { [weak self] data, context, isComplete, error in
                self?.handleMessage(data, context: context, isComplete: isComplete, error: error)
            }
        case .limited: receiveLimited(Data())
        case .pause: break
        }
    }

    /// Reads one message in chunks, failing as soon as it grows over the current cap's `maxMessageSize`. The cap is
    /// read per chunk and only ever rises, so a read in flight when it rises finishes its message under the new one.
    private func receiveLimited(_ buffer: Data) {
        let limit = state.withLock { $0.cap.maxMessageSize }
        let maximum = limit.map { $0 + 1 - buffer.count } ?? FrameCodec.maxFrameLength
        connection.receive(minimumIncompleteLength: 1, maximumLength: max(1, maximum)) { [weak self] data, context, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let cap = self.state.withLock { $0.cap }
            if let limit = cap.maxMessageSize, buffer.count > limit {
                self.end(throwing: cap == .handshake
                    ? WebSocketTransportError.handshakeMessageTooLarge(buffer.count)
                    : WebSocketTransportError.unadmittedMessageTooLarge(buffer.count))
                return
            }
            if isComplete || error != nil || context == nil {
                self.handleMessage(buffer.isEmpty && data == nil ? nil : buffer, context: context, isComplete: isComplete, error: error)
            } else {
                self.receiveLimited(buffer)
            }
        }
    }

    private func handleMessage(_ data: Data?, context: NWConnection.ContentContext?, isComplete: Bool, error: NWError?) {
        let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
        switch metadata?.opcode {
        case .binary:
            state.withLock { $0.receivedMessages += 1 }
            do {
                let frame = try FrameCodec.decodeBody(data ?? Data())
                let result = continuation.yield(frame)
                if case .dropped = result { throw FramedConnectionError.receiveBufferOverflow }
                let overBudget = state.withLock { state -> Bool in
                    if case .none = state.cap { return false }
                    return state.unread.yielded(frame.payload.count, result: result, capacity: frameCapacity) > Self.maxUnadmittedBufferedBytes
                }
                if overBudget { throw FramedConnectionError.receiveBufferOverflow }
            } catch {
                end(throwing: error)
                return
            }
        case .close:
            end(throwing: nil)
            return
        case .ping, .pong:
            // Control frames carry no Percolator data (Network answers pings itself); keep receiving.
            break
        case .some:
            end(throwing: WebSocketTransportError.unexpectedOpcode)
            return
        case nil:
            if let error {
                end(throwing: error)
                return
            }
            if isComplete {
                end(throwing: nil)
                return
            }
        }
        if let error {
            end(throwing: error)
            return
        }
        receiveNext()
    }

    /// Ends the transport: `error`, or nil for the peer's clean close (a `CancellationError` to a later `start()`). The
    /// phase records it first, so a `start()` after it (the handshake on an accepted connection the listener already
    /// started) throws it at once, never `.ready` nor whichever error the `.cancelled` callback brings later (#452).
    private func end(throwing error: (any Error)?) {
        settle(.failure(error ?? CancellationError()))
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        connection.cancel()
    }
}

extension WebSocketTransport {
    /// Server side, once ready: a header of the upgrade response the listener sent (read from the connection's
    /// WebSocket metadata).
    func upgradeResponseHeader(_ name: String) -> String? {
        let metadata = connection.metadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
        return metadata?.additionalServerHeaders?.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }
}

extension WebSocketTransport: HandshakeGatedTransport {
    var capsUntilAdmitted: Bool { accepted }

    /// Binary messages received so far (tests wait on it instead of racing the reader).
    var receivedMessageCount: Int { state.withLock { $0.receivedMessages } }

    func beginHandshake(receiving messages: Int) {
        state.withLock { $0.handshakeMessages = messages }
    }

    /// Lifts every cap (and a handshake pause): the gate admitted a known device.
    func admit() {
        let resume = state.withLock { state -> Bool in
            state.cap = .none
            state.unread = UnreadBytes()
            defer { state.paused = false }
            return state.paused
        }
        if resume { receiveNext() }
    }

    /// The handshake cap gives way to the unadmitted one (`admit()` lifts that) and receiving resumes.
    func handshakeCompleted() {
        let resume = state.withLock { state -> Bool in
            if case .handshake = state.cap { state.cap = .unadmitted }
            defer { state.paused = false }
            return state.paused
        }
        if resume { receiveNext() }
    }
}
