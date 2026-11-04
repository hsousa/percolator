import Foundation
import Network
import PercolatorClient
import PercolatorProtocol
import Synchronization

/// An in-process tunnel: `openPort(p)` connects to `127.0.0.1:p` here and pumps bytes between that socket and a real
/// `PortStream`. The Mac app can't depend on Core, so this stands in for the daemon (the upstream credit window is the
/// real `PortStream` one, acks are immediate). Counts opens so tests can see the forward being used. `map` renumbers remote
/// ports (remote -> the port dialled here), so a forward can bind the remote port's own number on this Mac (#278).
final class LoopbackTunnel: PortTunnelOpening, Sendable {
    private let nextID = Mutex<UInt32>(0)
    private let opens = Mutex(0)
    private let map: [UInt16: UInt16]
    var openCount: Int { opens.withLock { $0 } }

    init(map: [UInt16: UInt16] = [:]) {
        self.map = map
    }

    func openPort(_ port: UInt16) async throws -> PortStream {
        let target = map[port] ?? port
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target)!, using: .tcp)
        let queue = DispatchQueue(label: "percolator.test.loopback-tunnel")
        let done = Locked(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if done.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    // The daemon answers a refused dial with `portRefused`.
                    if done.claim() {
                        connection.cancel()
                        continuation.resume(throwing: ProtocolError(code: .portRefused, message: "\(error)"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        opens.withLock { $0 += 1 }
        let id = nextID.withLock { value in
            value += 1
            return PortWire.streamFlag | value
        }
        let box = Locked<PortStream?>(nil)
        let written = Locked<UInt64>(0)
        let stream = PortStream(streamID: id, sendFrame: { frame in
            guard let data = TerminalData(frame: frame), !data.bytes.isEmpty else { return }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: data.bytes, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
            let total = written.withLock { value in
                value += UInt64(data.bytes.count)
                return value
            }
            // The ack the daemon would send once the target took the bytes.
            box.withLock { $0 }?.receive(TerminalData(streamID: id, offset: total, bytes: Data()))
        }, requestClose: { _ in connection.cancel() })
        box.withLock { $0 = stream }
        Task {
            while true {
                let chunk: Data? = await withCheckedContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: PortWire.maxChunk) { data, _, isComplete, error in
                        let bytes = error == nil && data?.isEmpty == false ? data : nil
                        // A last chunk that came with the EOF is still delivered; the next receive reports the end.
                        continuation.resume(returning: bytes ?? (isComplete || error != nil ? nil : Data()))
                    }
                }
                guard let chunk else {
                    stream.end(.eof)
                    return
                }
                guard !chunk.isEmpty else { continue }
                // No downstream credit window here: the hosted pages transfer small bodies; the window is covered end to
                // end in Core (`PortForwardEndToEndTests`).
                stream.receive(TerminalData(streamID: id, offset: written.withLock { $0 }, bytes: chunk))
            }
        }
        return stream
    }
}

/// A lock around a value, shareable by `@Sendable` closures (a bare `Mutex` can't be captured).
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { mutex.withLock { body(&$0) } }
}

extension Locked where Value == Bool {
    /// True for the first caller only.
    func claim() -> Bool {
        withLock { done in
            defer { done = true }
            return !done
        }
    }
}
