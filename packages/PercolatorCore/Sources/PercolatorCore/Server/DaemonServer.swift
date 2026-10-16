import Foundation
import Network
import PercolatorProtocol

/// Listens on the daemon's Unix socket and serves each connection:
/// requests → `RequestHandler`; after `welcome`, every hub event is pushed.
public final class DaemonServer: @unchecked Sendable {
    private let socketPath: URL
    private let handler: RequestHandler
    private let hub: EventHub
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: NWListener?

    public init(socketPath: URL, handler: RequestHandler, hub: EventHub) {
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
    }

    public func start() async throws {
        try? FileManager.default.removeItem(at: socketPath)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: socketPath.path)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [handler, hub] connection in
            let framed = FramedConnection(connection)
            Task { await Self.serve(framed, handler: handler, hub: hub) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        chmod(socketPath.path, 0o600)
        lock.withLock { self.listener = listener }
    }

    public func stop() {
        let listener = lock.withLock {
            defer { self.listener = nil }
            return self.listener
        }
        listener?.cancel()
        try? FileManager.default.removeItem(at: socketPath)
    }

    static func serve(_ connection: FramedConnection, handler: RequestHandler, hub: EventHub) async {
        do {
            try await connection.start()
        } catch {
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
