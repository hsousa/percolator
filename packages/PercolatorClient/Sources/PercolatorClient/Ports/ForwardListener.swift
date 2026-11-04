import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// One local `127.0.0.1:any` listener forwarding to one remote loopback port (#259). Each accepted connection gets its own
/// tunnel stream. Held by `PortForwards`; `stop()` closes the listener and every accepted connection.
final class ForwardListener: @unchecked Sendable {
    let remotePort: UInt16
    private let source: PortForwards.Source
    private let listener: NWListener
    private let queue = DispatchQueue(label: "percolator.port-forward")
    private let boundPort = Mutex<UInt16>(0)
    private struct State {
        var refused = false
        var stopped = false
        var connections: [UUID: NWConnection] = [:]
        /// The listener reached `.cancelled` (its port is closed); `closed()` callers waiting for it.
        var listenerClosed = false
        var closeWaiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    var localPort: UInt16 { boundPort.withLock { $0 } }
    /// The last accepted connection's open was refused (nothing listens on the host's port).
    var isRefused: Bool { state.withLock { $0.refused } }
    /// `stop()` ran (released, closed, or the listener failed after ready): closed or closing, never handed to a lease.
    var isStopped: Bool { state.withLock { $0.stopped } }

    private init(remotePort: UInt16, source: @escaping PortForwards.Source) throws {
        self.remotePort = remotePort
        self.source = source
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start(remotePort: UInt16, source: @escaping PortForwards.Source) async throws -> ForwardListener {
        let forward = try ForwardListener(remotePort: remotePort, source: source)
        try await forward.run()
        return forward
    }

    private func run() async throws {
        let once = ResumeOnce()
        let nw = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    self?.boundPort.withLock { $0 = nw.port?.rawValue ?? 0 }
                    ready.resume()
                case .failed, .waiting:
                    if once.claim() {
                        nw.cancel()
                        ready.resume(throwing: PortForwardError.listenerFailed)
                    } else if case .failed = state {
                        // Died after ready: stopped, so `PortForwards`/`TabForwarding` replace it instead of handing out a dead port.
                        self?.stop()
                    }
                case .cancelled:
                    self?.listenerDidClose()
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            nw.start(queue: queue)
        }
        guard localPort != 0 else {
            stop()
            throw PortForwardError.listenerFailed
        }
    }

    func stop() {
        let live = state.withLock { s -> [NWConnection] in
            s.stopped = true
            defer { s.connections = [:] }
            return Array(s.connections.values)
        }
        listener.cancel()
        for connection in live { connection.cancel() }
    }

    /// Returns once the listener is cancelled (its port no longer accepts); call after `stop()`.
    func closed() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = state.withLock { s -> Bool in
                if s.listenerClosed { return true }
                s.closeWaiters.append(continuation)
                return false
            }
            if done { continuation.resume() }
        }
    }

    private func listenerDidClose() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.listenerClosed = true
            defer { s.closeWaiters = [] }
            return s.closeWaiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let stopped = state.withLock { s -> Bool in
            if s.stopped { return true }
            s.connections[id] = connection
            return false
        }
        guard !stopped else {
            connection.cancel()
            return
        }
        Task { [weak self] in
            await self?.serve(connection)
            self?.state.withLock { $0.connections[id] = nil }
        }
    }

    private func serve(_ local: NWConnection) async {
        local.start(queue: queue)
        guard let tunnel = await source() else {
            local.cancel()
            return
        }
        let stream: PortStream
        do {
            stream = try await tunnel.openPort(remotePort)
            state.withLock { $0.refused = false }
        } catch let error as ProtocolError where error.code == .portRefused {
            state.withLock { $0.refused = true }
            local.cancel()
            return
        } catch {
            local.cancel()
            return
        }
        await Self.pump(local, stream)
    }

    /// Both directions until either ends; each side waits for the other's previous step (the credit window rides on it).
    private static func pump(_ local: NWConnection, _ stream: PortStream) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while let data = await receive(local) {
                    do { try await stream.write(data) } catch { break }
                }
                await stream.close()
            }
            group.addTask {
                for await chunk in stream {
                    guard await send(local, chunk) else { break }
                }
                local.cancel()
            }
            await group.next()
            local.cancel()
            await stream.close()
            await group.waitForAll()
        }
    }

    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, error in
                continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
            }
        }
    }

    private static func send(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
    }
}
