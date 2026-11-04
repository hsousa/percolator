import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// The only addresses the daemon ever dials for a port tunnel, in dial order. There is no case for anything else, and
/// `PortDialing` has no host parameter: no request can name another host.
enum LoopbackAddress: String, CaseIterable, Sendable {
    case ipv4 = "127.0.0.1"
    case ipv6 = "::1"
}

enum PortDialError: Error, Equatable {
    case invalidPort, refused, timedOut
}

/// A connected TCP socket to a target on this host's loopback.
protocol PortSocket: Sendable {
    /// The next bytes (at most `maxLength`), or nil once the target closed in order. Throws on a socket error or `cancel()`.
    func receive(maxLength: Int) async throws -> Data?
    /// Returns once the kernel took `data`.
    func send(_ data: Data) async throws
    func cancel()
}

protocol PortDialing: Sendable {
    func dial(port: UInt16, address: LoopbackAddress, timeout: Duration) async throws -> any PortSocket
}

struct NetworkPortDialer: PortDialing {
    func dial(port: UInt16, address: LoopbackAddress, timeout: Duration) async throws -> any PortSocket {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { throw PortDialError.invalidPort }
        let parameters = NWParameters.tcp
        // Belt and braces: even a resolver surprise can't leave the loopback interface.
        parameters.requiredInterfaceType = .loopback
        let connection = NWConnection(host: NWEndpoint.Host(address.rawValue), port: endpointPort, using: parameters)
        let queue = DispatchQueue(label: "percolator.port-dial")
        let once = ResumeOnce()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.claim() { ready.resume() }
                    case .failed, .waiting:
                        // NWConnection parks a refused connect in `.waiting` and retries: a refusal is final here.
                        if once.claim() {
                            connection.cancel()
                            ready.resume(throwing: PortDialError.refused)
                        }
                    case .cancelled:
                        if once.claim() { ready.resume(throwing: CancellationError()) }
                    default:
                        break
                    }
                }
                queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout / .milliseconds(1)))) {
                    if once.claim() {
                        connection.cancel()
                        ready.resume(throwing: PortDialError.timedOut)
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
        connection.stateUpdateHandler = { _ in }
        return NWPortSocket(connection)
    }
}

final class NWPortSocket: PortSocket, @unchecked Sendable {
    private let connection: NWConnection
    /// The target's FIN arrived with the last bytes: the next read is EOF without asking `NWConnection` (which may
    /// answer a read past the end with `ENODATA` instead).
    private let finished = Mutex(false)
    init(_ connection: NWConnection) { self.connection = connection }

    /// A cancelled caller cancels the connection (its pending completion then fires with an error), so it never stays parked.
    func receive(maxLength: Int) async throws -> Data? {
        if finished.withLock({ $0 }) { return nil }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        // Bytes are delivered before what came with them: a FIN shows as EOF on the next read, an
                        // error again on the next read.
                        if isComplete, error == nil { self.finished.withLock { $0 = true } }
                        continuation.resume(returning: data)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    func cancel() { connection.cancel() }
}
