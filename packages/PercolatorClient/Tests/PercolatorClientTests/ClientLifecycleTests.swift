import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct ClientLifecycleTests {
    @Test(.timeLimit(.minutes(1)))
    func requestOnClosedClientThrowsConnectionClosed() async {
        let connection = FramedConnection(NWConnection(to: .unix(path: "/tmp/percolator-unused.sock"), using: .tcp))
        let client = DaemonClient(connection: connection)
        await client.close()
        await #expect(throws: ClientError.connectionClosed) {
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingARequestResumesWithCancellationError() async throws {
        let path = "/tmp/percolator-silent-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let accepted = AsyncStream.makeStream(of: Void.self)
        let (listener, held) = try await SilentServer.start(path: path, onAccept: { accepted.continuation.yield() })
        defer {
            listener.cancel()
            held.cancelAll()
        }

        // `connect` sends hello and then waits for a welcome that never comes.
        let attempt = Task {
            try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        }
        var iterator = accepted.stream.makeAsyncIterator()
        _ = await iterator.next()
        try await Task.sleep(for: .milliseconds(200))
        attempt.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await attempt.value
        }
    }
}

@Suite struct ClientDecodingTests {
    @Test(.timeLimit(.minutes(1)))
    func undecodableResponseFailsTheRequestInsteadOfHanging() async throws {
        let path = "/tmp/percolator-bogus-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await BogusResponder.start(path: path)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        }
    }
}

/// Answers every frame with a `res` for id 1 whose result kind this build doesn't know.
final class BogusResponder: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [FramedConnection] = []

    func cancelAll() {
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    static func start(path: String) async throws -> (NWListener, BogusResponder) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: parameters)
        let responder = BogusResponder()
        let queue = DispatchQueue(label: "percolator.bogus-responder")
        listener.newConnectionHandler = { connection in
            let framed = FramedConnection(connection)
            responder.lock.withLock { responder.connections.append(framed) }
            Task {
                try await framed.start()
                let json = #"{"id":1,"ok":true,"result":{"kind":"from-the-future","value":{}},"type":"res"}"#
                for try await _ in framed.frames {
                    try await framed.send(Frame(kind: .control, payload: Data(json.utf8)))
                }
            }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .waiting(let error), .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return (listener, responder)
    }
}

/// Accepts connections and never answers.
final class SilentServer: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [NWConnection] = []

    func cancelAll() {
        let all = lock.withLock { connections }
        all.forEach { $0.cancel() }
    }

    static func start(path: String, onAccept: @escaping @Sendable () -> Void) async throws -> (NWListener, SilentServer) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: parameters)
        let server = SilentServer()
        let queue = DispatchQueue(label: "percolator.silent-server")
        listener.newConnectionHandler = { connection in
            server.lock.withLock { server.connections.append(connection) }
            connection.start(queue: queue)
            onAccept()
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .waiting(let error), .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return (listener, server)
    }
}
