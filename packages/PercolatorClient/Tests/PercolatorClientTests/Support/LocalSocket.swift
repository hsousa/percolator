import Foundation
import Network
import PercolatorProtocol
import Testing

/// A TCP client to a local port, with async connect/send/receive, for talking to a forward listener.
final class LocalSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.test.local-socket")

    /// Throws when nothing accepts the connection.
    init(port: UInt16, host: String = "127.0.0.1") async throws {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = NSLock()
            nonisolated(unsafe) var done = false
            connection.stateUpdateHandler = { state in
                once.lock()
                defer { once.unlock() }
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    done = true
                    connection.cancel()
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
    }

    /// Up to `max` bytes; nil at EOF or on an error. Nothing within `deadline` records an issue and closes the socket
    /// (a continuation ignores the suite's time limit: without it a broken forward would hang the run, not fail it).
    func receive(max: Int = 64 * 1024, deadline: Duration = .seconds(10)) async -> Data? {
        let connection = connection
        let once = ResumeOnce()
        let timer = Task {
            try await Task.sleep(for: deadline)
            guard once.claim() else { return }
            Issue.record("LocalSocket.receive: nothing within \(deadline)")
            connection.cancel()
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, _, error in
                _ = once.claim()
                continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
            }
        }
    }

    /// Exactly `count` bytes, or what arrived before EOF.
    func receive(exactly count: Int) async -> Data {
        var data = Data()
        while data.count < count, let more = await receive(max: min(64 * 1024, count - data.count)) { data.append(more) }
        return data
    }

    func close() { connection.cancel() }

    /// Connects to `host:port`, expects "ping" echoed (an `EchoTunnel` forward), closes.
    static func expectEcho(_ port: UInt16, host: String) async throws {
        let socket = try await LocalSocket(port: port, host: host)
        #expect(await socket.send(Data("ping".utf8)), "\(host)")
        #expect(await socket.receive(exactly: 4) == Data("ping".utf8), "\(host)")
        socket.close()
    }
}
