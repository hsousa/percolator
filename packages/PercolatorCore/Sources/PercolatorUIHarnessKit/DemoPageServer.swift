import Foundation
import Network
import Synchronization

/// The Plant Therapist "dev server" (#1182): `GET` (any path) answers the one page on `127.0.0.1:<port>`, anything
/// else 405. Read-only and public by design (the page is fixture text), so no token, unlike `HarnessServer`.
final class DemoPageServer: Sendable {
    private let listener: NWListener
    private let page: Data
    private let queue = DispatchQueue(label: "percolator.ui-harness.demo-page")
    private let boundPort = Mutex<UInt16>(0)

    var port: UInt16 { boundPort.withLock { $0 } }
    var url: String { "http://127.0.0.1:\(port)/" }

    /// Listens on a port the system picks; returns once bound.
    static func start(page: Data) async throws -> DemoPageServer {
        let server = try DemoPageServer(page: page)
        try await server.run()
        return server
    }

    private init(page: Data) throws {
        self.page = page
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    private func run() async throws {
        let listener = listener
        let resumed = Mutex(false)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            Task { await self.serve(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                let claim = { resumed.withLock { done in defer { done = true }; return !done } }
                switch state {
                case .ready:
                    guard claim() else { return }
                    self?.boundPort.withLock { $0 = listener.port?.rawValue ?? 0 }
                    ready.resume()
                case .failed(let error):
                    if claim() { ready.resume(throwing: error) }
                case .cancelled:
                    if claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) async {
        defer { connection.cancel() }
        var head = Data()
        let marker = Data("\r\n\r\n".utf8)
        while head.range(of: marker) == nil {
            guard head.count <= HarnessServer.maxHeadBytes, let more = await HarnessServer.receive(connection) else { return }
            head.append(more)
        }
        let line = String(decoding: head.prefix { $0 != 13 }, as: UTF8.self)
        let response = Self.response(requestLine: line, page: page)
        await withCheckedContinuation { (sent: CheckedContinuation<Void, Never>) in
            connection.send(content: response, completion: .contentProcessed { _ in sent.resume() })
        }
    }

    /// The whole answer to `requestLine`: the page for a `GET`, else 405.
    static func response(requestLine: String, page: Data) -> Data {
        let isGet = requestLine.hasPrefix("GET ")
        let body = isGet ? page : Data()
        let status = isGet ? "200 OK" : "405 Method Not Allowed"
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if isGet { head += "Content-Type: text/html; charset=utf-8\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}
