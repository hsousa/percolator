import Foundation
import Network
import PercolatorProtocol

/// A Unix-socket `NWListener` handing out accepted connections.
final class UnixListener: @unchecked Sendable {
    let path = "/tmp/pct-\(UUID().uuidString.prefix(8)).sock"
    let connections: AsyncStream<NWConnection>
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.unix-listener")

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: path)
        listener = try NWListener(using: params)
        let (stream, continuation) = AsyncStream.makeStream(of: NWConnection.self)
        connections = stream
        listener.newConnectionHandler = { continuation.yield($0) }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { done.resume() }
                case .failed(let error), .waiting(let error): if once.claim() { done.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        try? FileManager.default.removeItem(atPath: path)
    }
}
