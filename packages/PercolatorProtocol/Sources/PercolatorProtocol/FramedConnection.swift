import Foundation
import Network
import Synchronization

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
    /// The Unix socket path doesn't fit `sockaddr_un.sun_path` (`PercolatorHome.maxSocketPathBytes`); nothing was dialled.
    case socketPathTooLong(path: String, bytes: Int, limit: Int)
}

extension FramedConnectionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .receiveBufferOverflow:
            "the connection fell too far behind"
        case .socketPathTooLong(let path, let bytes, let limit):
            "socket path is too long (\(bytes) bytes, the limit is \(limit)): \(path); use a shorter PERCOLATOR_HOME"
        }
    }
}

/// A stream-oriented NWConnection speaking Percolator frames.
/// All NWConnection callbacks run on `queue`, which also guards `decoder`.
public final class FramedConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.framed-connection")
    private var decoder = FrameDecoder()

    private enum Phase {
        case idle
        case starting
        case ready
        case failed(any Error)
    }

    private struct StartState {
        var phase = Phase.idle
        var waiters: [CheckedContinuation<Void, any Error>] = []
    }

    private let startState = Mutex(StartState())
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
    /// Throws `FramedConnectionError.socketPathTooLong` before any connection exists when the path doesn't fit `sockaddr_un`
    /// (the system would otherwise fail with a misleading "No such file or directory").
    public static func connect(unixPath: String) async throws -> FramedConnection {
        let bytes = unixPath.utf8.count
        guard bytes <= PercolatorHome.maxSocketPathBytes else {
            throw FramedConnectionError.socketPathTooLong(path: unixPath, bytes: bytes, limit: PercolatorHome.maxSocketPathBytes)
        }
        let attempt = { () async throws -> FramedConnection in
            let connection = FramedConnection(NWConnection(to: .unix(path: unixPath), using: .tcp))
            try await connection.start()
            return connection
        }
        return try await retryingNetworkDown(pause: { try await Task.sleep(for: $0) }, attempt)
    }

    static let networkDownAttempts = 4

    /// `body`, again after a growing pause (50, 100, 200 ms) while it fails `ENETDOWN`: Network.framework once reported
    /// that for a local socket whose daemon was listening, in a loaded full test run (#675; cause unconfirmed, a probe of
    /// 15000 concurrent connects and of a full backlog never produced it). Any other failure (refused, no socket: the
    /// daemon isn't there) fails at once, as does a cancelled pause.
    static func retryingNetworkDown<T: Sendable>(
        pause: (Duration) async throws -> Void, _ body: () async throws -> T
    ) async throws -> T {
        var delay = Duration.milliseconds(50)
        for _ in 1..<networkDownAttempts {
            do {
                return try await body()
            } catch NWError.posix(.ENETDOWN) {
                try await pause(delay)
                delay *= 2
            }
        }
        return try await body()
    }

    /// Starts the connection and begins delivering `frames` once it is ready. Safe to call again (or
    /// concurrently): later calls wait for the same outcome, and a failed or cancelled connection throws.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            enum Action { case resume, fail(any Error), begin, wait }
            let action = startState.withLock { state -> Action in
                switch state.phase {
                case .ready: return .resume
                case .failed(let error): return .fail(error)
                case .starting:
                    state.waiters.append(ready)
                    return .wait
                case .idle:
                    state.phase = .starting
                    state.waiters.append(ready)
                    return .begin
                }
            }
            switch action {
            case .resume: ready.resume()
            case .fail(let error): ready.resume(throwing: error)
            case .wait: break
            case .begin:
                connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
                connection.start(queue: queue)
            }
        }
    }

    private func settle(_ result: Result<Void, any Error>) {
        let waiters = startState.withLock { state -> [CheckedContinuation<Void, any Error>] in
            switch result {
            case .success:
                if case .starting = state.phase { state.phase = .ready }
            case .failure(let error):
                if case .failed = state.phase {} else { state.phase = .failed(error) }
            }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(with: result) }
    }

    private func handle(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            let first = startState.withLock { state -> Bool in
                if case .starting = state.phase { return true }
                return false
            }
            settle(.success(()))
            if first { receiveNext() }
        case .waiting(let error):
            // For a local socket "waiting" means the daemon isn't there; fail fast.
            settle(.failure(error))
            connection.cancel()
        case .failed(let error):
            settle(.failure(error))
            continuation.finish(throwing: error)
            connection.cancel()
        case .cancelled:
            settle(.failure(CancellationError()))
            continuation.finish()
        default:
            break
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

    /// Ends the connection. Before `start()` (a server stopping while an accepted connection's task hasn't started it yet)
    /// it also fails every later start and ends `frames`: a cancelled `NWConnection` that was never started reports no
    /// state, so a start after it would wait forever.
    public func cancel() {
        let neverStarted = startState.withLock { state -> Bool in
            guard case .idle = state.phase else { return false }
            state.phase = .failed(CancellationError())
            return true
        }
        connection.cancel()
        if neverStarted { continuation.finish() }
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
