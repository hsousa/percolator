import Foundation
import Network
import os

/// A one-page HTTP server on 127.0.0.1 (a free port) for browser tab tests: every request gets `html`, then the
/// connection closes. No test reaches the network.
final class FixtureHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "percolator.uitest.fixture-http")

    var url: String { "http://127.0.0.1:\(port)/" }

    init(html: String) throws {
        port = TestDaemon.freeLoopbackPort()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
        let body = Data(html.utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        let response = Data(head.utf8) + body
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    /// Waits (without blocking the test's thread) until the listener is ready, at most 5 s.
    func start() async throws {
        let state = OSAllocatedUnfairLock<NWListener.State>(initialState: .setup)
        listener.stateUpdateHandler = { new in state.withLock { $0 = new } }
        listener.start(queue: queue)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            switch state.withLock({ $0 }) {
            case .ready: return
            case .failed, .cancelled: throw HarnessError.listenerFailed("fixture HTTP server on port \(port)")
            default: try await Task.sleep(for: .milliseconds(20))
            }
        }
        throw HarnessError.timedOut("fixture HTTP server on port \(port)")
    }

    func stop() { listener.cancel() }
}
