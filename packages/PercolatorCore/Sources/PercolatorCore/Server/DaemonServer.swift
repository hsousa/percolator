import Foundation
import Network
import PercolatorProtocol

public enum DaemonServerError: Error, Equatable, Sendable {
    case alreadyRunning(String)
}

/// Listens on the daemon's Unix socket and serves each connection:
/// requests → `RequestHandler`; after `welcome`, every hub event is pushed.
public final class DaemonServer: @unchecked Sendable {
    private let socketPath: URL
    private let handler: RequestHandler
    private let hub: EventHub
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [UUID: (connection: FramedConnection, task: Task<Void, Never>)] = [:]

    public init(socketPath: URL, handler: RequestHandler, hub: EventHub) {
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
    }

    public func start() async throws {
        if FileManager.default.fileExists(atPath: socketPath.path) {
            if await Self.isLive(socketPath: socketPath.path) {
                throw DaemonServerError.alreadyRunning(socketPath.path)
            }
            try? FileManager.default.removeItem(at: socketPath)
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: socketPath.path)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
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
        guard chmod(socketPath.path, 0o600) == 0 else {
            let code = errno
            listener.cancel()
            try? FileManager.default.removeItem(at: socketPath)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EPERM)
        }
        lock.withLock { self.listener = listener }
    }

    public func stop() {
        let (listener, live) = lock.withLock {
            defer {
                self.listener = nil
                self.connections.removeAll()
            }
            return (self.listener, Array(self.connections.values))
        }
        listener?.cancel()
        for entry in live {
            entry.task.cancel()
            entry.connection.cancel()
        }
        try? FileManager.default.removeItem(at: socketPath)
    }

    private func accept(_ connection: NWConnection) {
        let framed = FramedConnection(connection)
        let id = UUID()
        // Created under the lock so the task's own removal can't run before registration.
        lock.withLock {
            let task = Task { [handler, hub, weak self] in
                await Self.serve(framed, handler: handler, hub: hub)
                self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            }
            connections[id] = (framed, task)
        }
    }

    /// True when something is accepting connections on the socket (bounded to about a second).
    private static func isLive(socketPath: String) async -> Bool {
        await withCheckedContinuation { (result: CheckedContinuation<Bool, Never>) in
            let probe = NWConnection(to: .unix(path: socketPath), using: .tcp)
            let probeQueue = DispatchQueue(label: "percolator.daemon-probe")
            let once = ResumeOnce()
            probe.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { result.resume(returning: true) }
                    probe.cancel()
                case .waiting, .failed, .cancelled:
                    if once.claim() { result.resume(returning: false) }
                    probe.cancel()
                default:
                    break
                }
            }
            probeQueue.asyncAfter(deadline: .now() + 1) {
                if once.claim() { result.resume(returning: false) }
                probe.cancel()
            }
            probe.start(queue: probeQueue)
        }
    }

    static func serve(_ connection: FramedConnection, handler: RequestHandler, hub: EventHub) async {
        do {
            try await connection.start()
        } catch {
            connection.cancel()
            return
        }
        // Subscribe before any snapshot is taken so no event can fall in the gap.
        let events = await hub.subscribe()
        var forwarding: Task<Void, Never>?
        defer {
            forwarding?.cancel()
            connection.cancel()
        }
        do {
            for try await frame in connection.frames {
                guard frame.kind == .control,
                      case let .request(id, request) = try Envelope(frame: frame) else { continue }
                let response = await handler.handle(request)
                try await connection.send(Envelope.response(id: id, response).frame())
                if forwarding == nil, case .welcome = response {
                    forwarding = Task {
                        for await event in events {
                            do {
                                try await connection.send(Envelope.event(event).frame())
                            } catch {
                                return
                            }
                        }
                    }
                }
            }
        } catch {
            // Connection dropped or sent garbage; tear it down.
        }
    }
}
