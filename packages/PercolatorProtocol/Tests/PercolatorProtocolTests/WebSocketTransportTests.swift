import Foundation
import Network
import Synchronization
import Testing
@testable import PercolatorProtocol

/// A bare `NWListener` for tests that need control over the server side (custom parameters, frame capacity).
private final class RawListener: @unchecked Sendable {
    let listener: NWListener
    let connections: AsyncStream<NWConnection>
    private let queue = DispatchQueue(label: "test.raw-listener")

    init(parameters: NWParameters) throws {
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let (stream, continuation) = AsyncStream.makeStream(of: NWConnection.self)
        connections = stream
        listener.newConnectionHandler = { continuation.yield($0) }
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.claim() { done.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error), .waiting(let error):
                    if once.claim() { done.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

/// A listener-side transport and a dialed client transport, connected over loopback.
private func pair() async throws -> (client: WebSocketTransport, server: WebSocketTransport, listener: WebSocketListener) {
    let listener = WebSocketListener(host: "127.0.0.1", port: 0)
    let port = try await listener.start()
    async let client = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
    var accepted = listener.accepted.makeAsyncIterator()
    let server = try #require(await accepted.next())
    try await server.start()
    // No Noise on top here: lift the limits as a completed handshake and an admitted device would.
    server.handshakeCompleted()
    server.admit()
    return (try await client, server, listener)
}

/// Dials until a dial is refused. A parallel test may re-bind the freed ephemeral port; such a dial connects,
/// is dropped, and the wait retries instead of failing on someone else's listener.
private func dialEventuallyRefused(port: UInt16) async -> Bool {
    await waitFor(every: .milliseconds(50)) {
        do {
            let transport = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
            transport.cancel()
            return false
        } catch {
            return true
        }
    }
}

@Suite(.timeLimit(.minutes(2))) struct WebSocketTransportTests {
    @Test(.timeLimit(.minutes(1)))
    func framesRoundTripBothWays() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); server.cancel(); listener.stop() }

        let big = Frame(kind: .data, payload: Data(repeating: 0xAB, count: 1 << 20))
        let first = [Frame(kind: .control, payload: Data("hi".utf8)), Frame(kind: .data, payload: Data()), big]
        for frame in first { try await client.send(frame) }
        #expect(try await collect(server, count: 3) == first)

        try await server.send(Frame(kind: .control, payload: Data("back".utf8)))
        try await server.send(big)
        #expect(try await collect(client, count: 2) == [Frame(kind: .control, payload: Data("back".utf8)), big])

        let many = (0..<100).map { Frame(kind: .data, payload: Data("\($0)".utf8)) }
        for frame in many { try await client.send(frame) }
        #expect(try await collect(server, count: 100) == many)
    }

    @Test(.timeLimit(.minutes(1)))
    func maxSizeFrameRoundTripsAndOversizeSendThrows() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); server.cancel(); listener.stop() }

        let max = Frame(kind: .data, payload: Data(count: FrameCodec.maxFrameLength - 1))
        try await client.send(max)
        #expect(try await collect(server, count: 1) == [max])

        let tooBig = Frame(kind: .data, payload: Data(count: FrameCodec.maxFrameLength))
        await #expect(throws: FrameError.frameTooLarge(FrameCodec.maxFrameLength + 1)) { try await client.send(tooBig) }
    }

    /// Dials the listener with a raw connection and returns it with the accepted, started transport.
    /// `gated` keeps the pre-handshake message limit (no handshake on top ever completes).
    private func rawPair(gated: Bool = false, headers: [String: String] = [:]) async throws -> (raw: NWConnection, server: WebSocketTransport, listener: WebSocketListener) {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        let url = URL(string: "ws://127.0.0.1:\(port)")!
        let raw = NWConnection(to: .url(url), using: WebSocketTransport.dialParameters(url: url, headers: headers))
        async let ready: Void = startAndWait(raw)
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        try await server.start()
        if !gated {
            server.handshakeCompleted()
            server.admit()
        }
        try await ready
        return (raw, server, listener)
    }

    @Test(.timeLimit(.minutes(1)))
    func textMessageFailsTheStream() async throws {
        let (raw, server, listener) = try await rawPair()
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try await sendRaw(raw, Data("hello".utf8), opcode: .text)
        #expect(await finalError(of: server) as? WebSocketTransportError == .unexpectedOpcode)
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownKindFailsTheStream() async throws {
        let (raw, server, listener) = try await rawPair()
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try await sendRaw(raw, Data([9, 1]), opcode: .binary)
        #expect(await finalError(of: server) as? FrameError == .unknownKind(9))
    }

    @Test(.timeLimit(.minutes(1)))
    func emptyBodyFailsTheStream() async throws {
        let (raw, server, listener) = try await rawPair()
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try await sendRaw(raw, Data(), opcode: .binary)
        #expect(await finalError(of: server) as? FrameError == .emptyFrame)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelEndsPeersFramesAndFailsSend() async throws {
        let (client, server, listener) = try await pair()
        defer { server.cancel(); listener.stop() }
        client.cancel()
        _ = await finalError(of: server) // terminates, with or without an error
        await #expect(throws: (any Error).self) { try await client.send(Frame(kind: .data, payload: Data([1]))) }
    }

    @Test(.timeLimit(.minutes(1)))
    func dialToAClosedPortThrows() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        listener.stop()
        for await _ in listener.stopped {}
        #expect(await dialEventuallyRefused(port: port))
    }

    /// A plain TCP server that accepts and never answers the upgrade: the dial hangs until it is cancelled, which
    /// ends it at once (not when the OS gives up) and closes the socket.
    @Test(.timeLimit(.minutes(1)))
    func cancellingADialThatNeverUpgradesReturnsPromptlyAndClosesTheSocket() async throws {
        let raw = try RawListener(parameters: .tcp)
        let port = try await raw.start()
        defer { raw.stop() }
        let dial = Task { try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!) }
        var accepted = raw.connections.makeAsyncIterator()
        let server = try #require(await accepted.next())
        defer { server.cancel() }
        server.start(queue: DispatchQueue(label: "test.silent-server"))
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        dial.cancel()
        await #expect(throws: (any Error).self) { _ = try await dial.value }
        // Uncancelled, the dial never ends (`connect` has no timeout of its own).
        #expect(ContinuousClock.now - cancelled < TestTiming.prompt)
        // The client's socket is gone: the server reads the upgrade request, then the end of the stream.
        #expect(await finishes { await Self.readUntilClosed(server) })
    }

    /// Reads until the peer closes (or the connection fails).
    private static func readUntilClosed(_ connection: NWConnection) async {
        while await withCheckedContinuation({ (more: CheckedContinuation<Bool, Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, isComplete, error in
                more.resume(returning: !isComplete && error == nil)
            }
        }) {}
    }

    /// Network.framework exposes the upgrade request server-side through `setClientRequestHandler`, so a real
    /// `NWListener` with that handler checks the header; no raw TCP server is needed.
    @Test(.timeLimit(.minutes(1)))
    func headersReachTheServer() async throws {
        let seen = Mutex<[(String, String)]>([])
        let params = WebSocketTransport.parameters(tls: false, headers: [:])
        let ws = try #require(params.defaultProtocolStack.applicationProtocols.first as? NWProtocolWebSocket.Options)
        ws.setClientRequestHandler(DispatchQueue(label: "test.ws-request")) { _, headers in
            seen.withLock { $0 = headers }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let raw = try RawListener(parameters: params)
        let port = try await raw.start()
        defer { raw.stop() }

        async let client = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!, headers: ["X-Percolator-Test": "1"])
        var accepted = raw.connections.makeAsyncIterator()
        let connection = try #require(await accepted.next())
        let server = WebSocketTransport(connection)
        try await server.start()
        let dialed = try await client
        defer { dialed.cancel(); server.cancel() }

        let headers = seen.withLock { $0 }
        #expect(headers.contains { $0.0.lowercased() == "x-percolator-test" && $0.1 == "1" })
    }

    @Test(.timeLimit(.minutes(1)))
    func bufferOverflowEndsTheStream() async throws {
        let raw = try RawListener(parameters: WebSocketTransport.parameters(tls: false, headers: [:]))
        let port = try await raw.start()
        defer { raw.stop() }
        async let client = WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        var accepted = raw.connections.makeAsyncIterator()
        let server = WebSocketTransport(try #require(await accepted.next()), frameCapacity: 1)
        try await server.start()
        let dialed = try await client
        defer { dialed.cancel(); server.cancel() }

        // Nobody reads `server.frames`, so the second frame overflows the capacity-1 buffer. The server finishes
        // the stream with the error before it cancels the socket, so once the dialed side saw the close the
        // server's error is already set.
        for i in 0..<50 { try? await dialed.send(Frame(kind: .data, payload: Data([UInt8(i)]))) }
        #expect(await finishes { _ = await finalError(of: dialed) })
        #expect(await finalError(of: server) as? FramedConnectionError == .receiveBufferOverflow)
    }

    @Test func unsupportedSchemeThrows() async throws {
        await #expect(throws: URLError(.unsupportedURL)) {
            _ = try await WebSocketTransport.connect(url: URL(string: "http://x")!)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func listenerStopFinishesAcceptedAndRefusesNewDials() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        listener.stop()
        var accepted = listener.accepted.makeAsyncIterator()
        #expect(await accepted.next() == nil)
        for await _ in listener.stopped {}
        #expect(await dialEventuallyRefused(port: port))
    }

    @Test(.timeLimit(.minutes(1)))
    func startOnAReadyTransportIsANoOp() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); server.cancel(); listener.stop() }
        try await client.start()
        try await server.start()
        try await client.send(Frame(kind: .data, payload: Data([7])))
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([7]))])
    }

    @Test(.timeLimit(.minutes(1)))
    func startWithEmptyHostThrows() async throws {
        let listener = WebSocketListener(host: "", port: 0)
        await #expect(throws: WebSocketListenerError.emptyHost) { _ = try await listener.start() }
    }

    @Test(.timeLimit(.minutes(2)))
    func backlogOverflowCancelsTheEvictedOldestAndServesTheNewest() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        let extra = 6
        var clients: [WebSocketTransport] = []
        defer { clients.forEach { $0.cancel() } }
        // Only upgraded connections are queued: dial real WebSocket clients, one at a time so the queue order
        // is dial order.
        for _ in 0..<(WebSocketListener.acceptBacklog + extra) {
            clients.append(try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!))
        }

        // The `extra` oldest connections are evicted and cancelled: their peers see the close.
        for evicted in clients.prefix(extra) {
            #expect(await finishes { _ = await finalError(of: evicted) })
        }

        var accepted = listener.accepted.makeAsyncIterator()
        var last: WebSocketTransport?
        for _ in 0..<WebSocketListener.acceptBacklog { last = await accepted.next() }
        let server = try #require(last)
        defer { server.cancel() }
        server.handshakeCompleted()
        let newest = try #require(clients.last)
        try await newest.send(Frame(kind: .data, payload: Data([1])))
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([1]))])
    }

    @Test(.timeLimit(.minutes(1)))
    func stopCancelsUnconsumedConnections() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        let raw = try await dialTCP(port: port)
        defer { raw.cancel() }
        listener.stop()
        #expect(await finishes { await awaitClosed(raw) })
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingTheConsumerClosesTheConnection() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); server.cancel(); listener.stop() }
        let consumer = Task { for try await _ in server.frames {} }
        try await client.send(Frame(kind: .data, payload: Data([1])))
        consumer.cancel()
        #expect(await finishes { _ = await finalError(of: client) })
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelOnAnUnstartedTransportFinishesFramesAndStartThrows() async throws {
        let url = URL(string: "ws://127.0.0.1:9")!
        let connection = NWConnection(to: .url(url), using: WebSocketTransport.dialParameters(url: url, headers: [:]))
        let transport = WebSocketTransport(connection)
        transport.cancel()
        #expect(await finishes { _ = await finalError(of: transport) })
        await #expect(throws: CancellationError.self) { try await transport.start() }
    }

    @Test(.timeLimit(.minutes(1)))
    func startAfterCancelOnAReadyTransportThrows() async throws {
        let (client, server, listener) = try await pair()
        defer { server.cancel(); listener.stop() }
        client.cancel()
        await #expect(throws: CancellationError.self) { try await client.start() }
    }

    /// Network enforces `maximumMessageSize` itself: the receiving side closes the connection (the stream
    /// finishes, with or without an error) and nothing crashes.
    @Test(.timeLimit(.minutes(1)))
    func oversizedMessageEndsTheStream() async throws {
        let (raw, server, listener) = try await rawPair()
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try? await sendRaw(raw, Data(count: FrameCodec.maxFrameLength + 1), opcode: .binary)
        #expect(await finishes(within: .seconds(30)) { _ = await finalError(of: server) })
    }

    @Test(.timeLimit(.minutes(1)))
    func peerPingsAndPongsAreIgnored() async throws {
        let (raw, server, listener) = try await rawPair()
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try await sendRaw(raw, Data(), opcode: .ping)
        try await sendRaw(raw, Data(), opcode: .pong)
        try await sendRaw(raw, Data([FrameKind.data.rawValue, 5]), opcode: .binary)
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([5]))])
        // Still open: another frame after the control messages.
        try await sendRaw(raw, Data([FrameKind.data.rawValue, 6]), opcode: .binary)
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([6]))])
    }

    @Test(.timeLimit(.minutes(1)))
    func startAfterTheConnectionDiedThrows() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); listener.stop() }
        client.cancel()
        _ = await finalError(of: server)
        // The transport's phase follows the connection's `.cancelled` callback; wait for it.
        #expect(await waitFor {
            do { try await server.start(); return false } catch { return true }
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func firstMessageOverTheHandshakeLimitClosesTheConnection() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try? await sendRaw(raw, Data(count: 4096), opcode: .binary)
        let error = await finalError(of: server)
        guard case .handshakeMessageTooLarge(let read)? = error as? WebSocketTransportError else {
            Issue.record("expected handshakeMessageTooLarge, got \(String(describing: error))"); return
        }
        // Read in chunks: the transport stops one byte past the limit instead of buffering the whole message.
        #expect(read == WebSocketTransport.maxHandshakeMessageSize + 1)
        #expect(await finishes { await awaitClosed(raw) })
    }

    /// #452: the listener starts an accepted transport, so an oversized first message can end it before the
    /// handshake on top calls `start()`. That later `start()` throws the reason, not the `.cancelled` callback's
    /// `CancellationError` (nor succeeds, if that callback is still in flight).
    @Test(.timeLimit(.minutes(1)))
    func startAfterAnOversizedFirstMessageThrowsTheLimit() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try? await sendRaw(raw, Data(count: 4096), opcode: .binary)
        #expect(await finishes { await awaitClosed(raw) })
        do {
            try await server.start()
            Issue.record("start() succeeded on a transport that failed")
        } catch {
            guard case .handshakeMessageTooLarge? = error as? WebSocketTransportError else {
                Issue.record("expected handshakeMessageTooLarge, got \(error)"); return
            }
        }
    }

    /// The same order with a clean close: a `start()` after it throws at once, never reports a dead transport ready.
    @Test(.timeLimit(.minutes(1)))
    func startAfterThePeersCloseThrows() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        try? await sendRaw(raw, Data(), opcode: .close)
        #expect(await finishes { await awaitClosed(raw) })
        // The raw side can see the close answered before the transport's own receive ends it (a loaded CI runner,
        // #1234): "after the close" is once the transport's frames ended cleanly.
        let end = Mutex("never ended")
        #expect(await finishes {
            let error = await finalError(of: server)
            end.withLock { $0 = error.map { "\($0)" } ?? "clean" }
        })
        #expect(end.withLock { $0 } == "clean")
        await #expect(throws: CancellationError.self) { try await server.start() }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageAtTheHandshakeLimitPasses() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        let payload = Data(repeating: 7, count: SecureTransport.maxHandshakeMessageLength)
        try await sendRaw(raw, Data([FrameKind.data.rawValue]) + payload, opcode: .binary)
        try await sendRaw(raw, Data(), opcode: .ping)
        try await sendRaw(raw, Data([FrameKind.data.rawValue, 1]), opcode: .binary)
        #expect(try await collect(server, count: 2) == [Frame(kind: .data, payload: payload), Frame(kind: .data, payload: Data([1]))])
    }

    /// After the messages the handshake reads, nothing more is received until it completes (then with the unadmitted cap),
    /// so a frame sent right after the handshake is never judged by the pre-handshake limit.
    @Test(.timeLimit(.minutes(1)))
    func receivingPausesAfterTheHandshakeMessagesUntilItCompletes() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        server.beginHandshake(receiving: 1)
        // Over the handshake cap, within the unadmitted one (no `admit()` here).
        let big = Frame(kind: .data, payload: Data(repeating: 0xCD, count: 32 * 1024))
        try await sendRaw(raw, Data([FrameKind.data.rawValue, 1]), opcode: .binary)
        try await sendRaw(raw, try FrameCodec.encodeBody(big), opcode: .binary)
        var iterator = server.frames.makeAsyncIterator()
        #expect(try await iterator.next() == Frame(kind: .data, payload: Data([1])))
        try await Task.sleep(for: .milliseconds(300))
        server.handshakeCompleted()
        #expect(try await iterator.next() == big)
    }

    /// #525: past the handshake but before `admit()`, a message over `maxUnadmittedMessageSize` closes the connection
    /// (read in chunks: one byte past the cap is all that's buffered); one at the cap passes.
    @Test(.timeLimit(.minutes(1)))
    func beforeAdmissionAMessageOverTheUnadmittedLimitClosesTheConnection() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        server.handshakeCompleted()
        let limit = WebSocketTransport.maxUnadmittedMessageSize
        let atLimit = Frame(kind: .data, payload: Data(repeating: 3, count: limit - 1))
        try await sendRaw(raw, try FrameCodec.encodeBody(atLimit), opcode: .binary)
        #expect(try await collect(server, count: 1) == [atLimit])
        try? await sendRaw(raw, Data(count: limit + 4096), opcode: .binary)
        let error = await finalError(of: server)
        guard case .unadmittedMessageTooLarge(let read)? = error as? WebSocketTransportError else {
            Issue.record("expected unadmittedMessageTooLarge, got \(String(describing: error))"); return
        }
        #expect(read == limit + 1)
        #expect(await finishes { await awaitClosed(raw) })
    }

    /// #525: before `admit()`, frames the consumer hasn't read are capped in bytes (a peer that floods while the gate is
    /// stalled can't grow the buffer): past `maxUnadmittedBufferedBytes` the connection closes.
    @Test(.timeLimit(.minutes(1)))
    func beforeAdmissionUnreadFramesPastTheByteBudgetCloseTheConnection() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        server.handshakeCompleted()
        let body = try FrameCodec.encodeBody(Frame(kind: .data, payload: Data(count: WebSocketTransport.maxUnadmittedMessageSize - 1)))
        let count = WebSocketTransport.maxUnadmittedBufferedBytes / body.count + 2
        #expect(count < FramedConnection.defaultFrameCapacity)
        for _ in 0..<count { try? await sendRaw(raw, body, opcode: .binary) }
        // A send returns once the bytes leave this process: read nothing before the server took the flood in (a reader
        // waiting already gets each frame directly, nothing would stay unread).
        let overflowAt = WebSocketTransport.maxUnadmittedBufferedBytes / (body.count - 1) + 1
        #expect(await eventually { server.receivedMessageCount >= overflowAt })
        // The stream's end first: draining it is cancellable (a regression fails at the time limit), `awaitClosed` isn't.
        let error = await finalError(of: server)
        #expect(error as? FramedConnectionError == .receiveBufferOverflow)
        guard error != nil else { return }
        #expect(await finishes { await awaitClosed(raw) })
    }

    /// #525: `admit()` lifts both caps: full-size messages, and an unread backlog past the byte budget is kept.
    @Test(.timeLimit(.minutes(1)))
    func anAdmittedTransportTakesFullSizeMessagesAndAnUnreadBacklog() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        server.handshakeCompleted()
        server.admit()
        let big = Frame(kind: .data, payload: Data(repeating: 0xEE, count: 1 << 20))
        let body = try FrameCodec.encodeBody(big)
        for _ in 0..<3 { try await sendRaw(raw, body, opcode: .binary) }
        #expect(try await collect(server, count: 3) == [big, big, big])
    }

    /// `admit()` during the handshake (not a path the daemon takes) still lifts every limit, the pause included.
    @Test(.timeLimit(.minutes(1)))
    func admitBeforeTheHandshakeCompletesLiftsTheLimitAndThePause() async throws {
        let (raw, server, listener) = try await rawPair(gated: true)
        defer { raw.cancel(); server.cancel(); listener.stop() }
        server.beginHandshake(receiving: 1)
        try await sendRaw(raw, Data([FrameKind.data.rawValue, 1]), opcode: .binary)
        var iterator = server.frames.makeAsyncIterator()
        #expect(try await iterator.next() == Frame(kind: .data, payload: Data([1])))
        // Paused here: sending first would block on a receiver that never reads (not cancellable).
        server.admit()
        let big = Frame(kind: .data, payload: Data(repeating: 0xCD, count: 1 << 20))
        try await sendRaw(raw, try FrameCodec.encodeBody(big), opcode: .binary)
        #expect(try await iterator.next() == big)
    }

    @Test(.timeLimit(.minutes(1)))
    func acceptedTransportsKnowTheirPeerAddress() async throws {
        let (client, server, listener) = try await pair()
        defer { client.cancel(); server.cancel(); listener.stop() }
        #expect(server.remoteAddress == "127.0.0.1")
        #expect(client.remoteAddress == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func startingTheListenerTwiceThrows() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        _ = try await listener.start()
        defer { listener.stop() }
        await #expect(throws: WebSocketListenerError.alreadyStarted) { _ = try await listener.start() }
    }
}

@Suite(.timeLimit(.minutes(1))) struct FramedConnectionStartTests {
    @Test(.timeLimit(.minutes(1)))
    func startOnAReadyConnectionReturnsPromptly() async throws {
        let unix = try UnixListener()
        try await unix.start()
        defer { unix.stop() }
        let client = try await SocketTransport.connect(unixPath: unix.path)
        defer { client.cancel() }
        #expect(await finishes { try? await client.start() })
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentStartsBothComplete() async throws {
        let unix = try UnixListener()
        try await unix.start()
        defer { unix.stop() }
        let client = FramedConnection(NWConnection(to: .unix(path: unix.path), using: .tcp))
        defer { client.cancel() }
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do { try await client.start(); return true } catch { return false }
                }
            }
            var out: [Bool] = []
            for await r in group { out.append(r) }
            return out
        }
        #expect(results == [true, true])
    }

    @Test(.timeLimit(.minutes(1)))
    func startOnAFailedConnectionThrows() async throws {
        let client = FramedConnection(NWConnection(to: .unix(path: "/tmp/pct-missing-\(UUID().uuidString.prefix(8)).sock"), using: .tcp))
        await #expect(throws: (any Error).self) { try await client.start() }
        await #expect(throws: (any Error).self) { try await client.start() }
    }
}

/// #525: the unread-byte count a capped stream keeps from what `yield` reports.
@Suite(.timeLimit(.minutes(1))) struct UnreadBytesTests {
    private func yield(_ continuation: AsyncThrowingStream<Int, any Error>.Continuation) -> AsyncThrowingStream<Int, any Error>.Continuation.YieldResult {
        continuation.yield(0)
    }

    @Test func countsOnlyWhatTheStreamStillHolds() async {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Int.self, bufferingPolicy: .bufferingOldest(8))
        var unread = UnreadBytes()
        #expect(unread.yielded(10, result: yield(continuation), capacity: 8) == 10)
        #expect(unread.yielded(20, result: yield(continuation), capacity: 8) == 30)
        var iterator = stream.makeAsyncIterator()
        _ = try? await iterator.next()
        // One read: the oldest (10) left the buffer.
        #expect(unread.yielded(5, result: yield(continuation), capacity: 8) == 25)
        _ = try? await iterator.next()
        _ = try? await iterator.next()
        #expect(unread.yielded(1, result: yield(continuation), capacity: 8) == 1)
    }

    /// The stream is kept alive (a dropped one would answer `terminated`, not `dropped`).
    @Test func aDroppedYieldAddsNothing() {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Int.self, bufferingPolicy: .bufferingOldest(1))
        var unread = UnreadBytes()
        #expect(unread.yielded(7, result: yield(continuation), capacity: 1) == 7)
        #expect(unread.yielded(9, result: yield(continuation), capacity: 1) == 7)
        withExtendedLifetime(stream) {}
    }

    /// Many frames read as they come: the record of sizes is compacted, the count stays exact.
    @Test func compactsWhatWasRead() async {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Int.self, bufferingPolicy: .bufferingOldest(4))
        var iterator = stream.makeAsyncIterator()
        var unread = UnreadBytes()
        for _ in 0..<500 {
            #expect(unread.yielded(3, result: yield(continuation), capacity: 4) == 3)
            _ = try? await iterator.next()
        }
        #expect(unread.yielded(3, result: yield(continuation), capacity: 4) == 3)
        #expect(unread.yielded(4, result: yield(continuation), capacity: 4) == 7)
    }
}
