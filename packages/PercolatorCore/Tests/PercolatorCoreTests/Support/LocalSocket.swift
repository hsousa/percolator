import Foundation
import Network
import PercolatorProtocol
import Testing

/// A TCP client to a local port (a forward's listener), with async connect/send/receive. Same as the Client tests' one.
final class LocalSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.test.local-socket")

    /// Throws when nothing accepts the connection.
    init(port: UInt16) async throws {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    guard once.claim() else { return }
                    connection.cancel()
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    /// Completes once the kernel took every byte (false on an error or `close()`); a peer that stops reading holds it.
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

    /// Everything up to EOF (bounded by `limit`).
    func receiveToEOF(limit: Int = 64 * 1024 * 1024) async -> Data {
        var data = Data()
        while data.count < limit, let more = await receive() { data.append(more) }
        return data
    }

    func close() { connection.cancel() }
}

/// Runs `body` with a deadline: past `limit` it records an issue and runs `unpark` (for a `PortStream`, `close()`: a
/// reader parked in `next()` or a writer parked on the window ignores task cancellation), so a regression fails fast
/// instead of hanging the run (continuations ignore the suite time limit). `body`'s result is returned either way.
func withDeadline<T>(
    _ what: String,
    limit: Duration = .seconds(120),
    _ body: () async throws -> T,
    unpark: @escaping @Sendable () async -> Void
) async rethrows -> T {
    let timer = Task {
        try await Task.sleep(for: limit)
        Issue.record("\(what): not done within \(limit)")
        await unpark()
    }
    defer { timer.cancel() }
    return try await body()
}
