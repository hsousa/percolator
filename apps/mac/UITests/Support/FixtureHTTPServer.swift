import Foundation
import Network
import os

/// A one-page HTTP server on 127.0.0.1 for browser tab tests: every request gets `html`, then the connection closes.
/// It binds port 0 and `start()` reads the bound port (never a "free" port found first, #777). No test reaches the
/// network.
final class FixtureHTTPServer: @unchecked Sendable {
    /// The bound port; 0 until `start()` returned.
    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "percolator.uitest.fixture-http")
    private let served = OSAllocatedUnfairLock(initialState: 0)
    private let paths = OSAllocatedUnfairLock<[String]>(initialState: [])

    var url: String { "http://127.0.0.1:\(port)/" }
    /// Requests answered so far (a reload must reach the server, not a cache).
    var requests: Int { served.withLock { $0 } }
    /// Each request's target ("/e/click"), in arrival order (#323: the page reports input by fetching).
    var requestPaths: [String] { paths.withLock { $0 } }

    convenience init(html: String) throws {
        try self.init(page: { _ in html })
    }

    /// Every request gets `page(host)`, `host` = the request's `Host` header ("" when absent): a page reached through a
    /// forward (#259) shows the forward's port, not the one in the URL the tab shows.
    /// `status`: with its headers, one per line (a server that asks to sign in).
    init(status: String = "200 OK", page: @escaping @Sendable (_ hostHeader: String) -> String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [queue, served, paths] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                paths.withLock { $0.append(Self.target(in: data ?? Data())) }
                served.withLock { $0 += 1 }
                let body = Data(page(Self.hostHeader(in: data ?? Data())).utf8)
                let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    /// The request-target of a request's first line ("GET /x HTTP/1.1" -> "/x"); "" when absent.
    private static func target(in request: Data) -> String {
        let text = String(decoding: request, as: UTF8.self)
        guard let line = text.split(separator: "\r\n").first else { return "" }
        let parts = line.split(separator: " ")
        return parts.count >= 2 ? String(parts[1]) : ""
    }

    /// The `Host` header of a request's head (one read: browsers send the head in one segment).
    private static func hostHeader(in request: Data) -> String {
        let text = String(decoding: request, as: UTF8.self)
        for line in text.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "host" { return parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }

    /// Waits (without blocking the test's thread) until the listener is ready, at most 5 s, and reads its port.
    func start() async throws {
        let state = OSAllocatedUnfairLock<NWListener.State>(initialState: .setup)
        listener.stateUpdateHandler = { new in state.withLock { $0 = new } }
        listener.start(queue: queue)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            switch state.withLock({ $0 }) {
            case .ready:
                guard let bound = listener.port?.rawValue, bound != 0 else { throw HarnessError.listenerFailed("fixture HTTP server (no port)") }
                port = bound
                return
            case .failed, .cancelled: throw HarnessError.listenerFailed("fixture HTTP server")
            default: try await Task.sleep(for: .milliseconds(20))
            }
        }
        throw HarnessError.timedOut("fixture HTTP server")
    }

    func stop() { listener.cancel() }
}
