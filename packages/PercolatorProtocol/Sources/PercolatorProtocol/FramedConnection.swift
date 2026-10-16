import Foundation
import Network

/// Thread-safe "first caller wins" flag for resuming a continuation exactly once.
public final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    public init() {}

    public func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

public enum FramedConnectionError: Error, Equatable, Sendable {
    /// The consumer of `frames` fell too far behind.
    case receiveBufferOverflow
}

/// A stream-oriented NWConnection speaking Percolator frames.
/// All NWConnection callbacks run on `queue`, which also guards `decoder`.
public final class FramedConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.framed-connection")
    private var decoder = FrameDecoder()
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    public let frames: AsyncThrowingStream<Frame, any Error>

    /// Frames that may queue unread before the connection is dropped.
    public static let defaultFrameCapacity = 1024

    public init(_ connection: NWConnection, frameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        precondition(frameCapacity > 0, "frameCapacity must be positive")
        self.connection = connection
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(frameCapacity))
        self.frames = stream
        self.continuation = continuation
    }

    /// Connects to a daemon listening on a Unix domain socket.
    public static func connect(unixPath: String) async throws -> FramedConnection {
        let connection = FramedConnection(NWConnection(to: .unix(path: unixPath), using: .tcp))
        try await connection.start()
        return connection
    }

    /// Starts the connection and begins delivering `frames` once it is ready.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                    self?.receiveNext()
                case .waiting(let error):
                    // For a local socket "waiting" means the daemon isn't there; fail fast.
                    if once.claim() { ready.resume(throwing: error) }
                    self?.connection.cancel()
                case .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                    self?.continuation.finish(throwing: error)
                    self?.connection.cancel()
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                    self?.continuation.finish()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ frame: Frame) async throws {
        let data = try FrameCodec.encode(frame)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    done.resume(throwing: error)
                } else {
                    done.resume()
                }
            })
        }
    }

    public func cancel() {
        connection.cancel()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for frame in try self.decoder.append(data) {
                        if case .dropped = self.continuation.yield(frame) {
                            throw FramedConnectionError.receiveBufferOverflow
                        }
                    }
                } catch {
                    self.continuation.finish(throwing: error)
                    self.connection.cancel()
                    return
                }
            }
            if let error {
                self.continuation.finish(throwing: error)
                return
            }
            if isComplete {
                self.continuation.finish()
                self.connection.cancel()
                return
            }
            self.receiveNext()
        }
    }
}
