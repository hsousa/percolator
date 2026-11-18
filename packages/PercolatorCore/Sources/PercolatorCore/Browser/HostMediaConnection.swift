import Darwin
import Foundation
import Synchronization

/// The daemon end of the host's media connection (#317).
protocol BrowserHostMediaConnection: Sendable {
    /// Finished on EOF, socket error, oversize or malformed record.
    var records: AsyncStream<HostMediaRecord> { get }
    /// Serialized whole lines; throws when the connection is gone.
    func send(_ control: HostMediaControl) async throws
    func close() async
}

/// The production media connection (`UnixSocketHostConnection.openMedia()`), already authenticated and past the `media`
/// reply. One reader thread (`HostSocket.readLoop`) feeds `HostMediaCodec.next`; records go into a stream that keeps the
/// OLDEST `recordBuffer` (frames must stay in order): a consumer that falls that far behind loses the connection (stream
/// finished, socket shut down) and reconnects; the host restarts its sessions with keyframes. Oversize/malformed record,
/// EOF, `close()`, a consumer that stops iterating, or the host process exiting (the owning `UnixSocketHostConnection`'s exit
/// watcher shuts `socket`; no per-connection waiter) also end it.
final class UnixSocketMediaConnection: BrowserHostMediaConnection {
    /// The `media` request's id (the auth line is 1).
    static let handshakeID = 2
    static let recordBuffer = 64

    let records: AsyncStream<HostMediaRecord>
    let stuckWriteLimit: Duration
    /// Shared with `UnixSocketHostConnection`, which shuts it on host exit or when a newer media connection replaces this one.
    let socket: HostSocket
    private let gate = LineGate()
    /// Last control id sent (ids from 1, per connection).
    private let lastID = Mutex(0)
    /// Times `stuckWriteLimit` (the owning host connection's `now`).
    private let now: @Sendable () -> ContinuousClock.Instant

    /// `pending` = bytes read after the `media` reply (the first records). `onReaderExit` (test seam) runs on the reader thread after the stream finished.
    init(
        fd: Int32, pending: Data = Data(), stuckWriteLimit: Duration = UnixSocketHostConnection.defaultStuckWriteLimit,
        now: @escaping @Sendable () -> ContinuousClock.Instant, onReaderExit: (@Sendable () -> Void)? = nil
    ) {
        self.now = now
        let socket = HostSocket(fd: fd)
        let (records, continuation) = AsyncStream.makeStream(of: HostMediaRecord.self,
                                                             bufferingPolicy: .bufferingOldest(Self.recordBuffer))
        // A consumer that stops iterating: nobody takes records any more.
        continuation.onTermination = { _ in socket.shutdown() }
        self.socket = socket
        self.records = records
        self.stuckWriteLimit = stuckWriteLimit
        Thread.detachNewThread {
            var buffer = Data()
            socket.readLoop(pending: pending) { bytes in
                if buffer.isEmpty {
                    buffer = bytes
                } else {
                    // `next` leaves a slice: re-base once (drops the consumed prefix), then a big record's chunks append
                    // in place.
                    if buffer.startIndex != 0 { buffer = Data(buffer) }
                    buffer.append(bytes)
                }
                do {
                    // One at a time: records before a hostile one are still delivered.
                    while let record = try HostMediaCodec.next(&buffer) {
                        guard case .enqueued = continuation.yield(record) else { return false } // full or terminated
                    }
                    return true
                } catch {
                    return false
                }
            }
            continuation.finish()
            onReaderExit?()
        }
    }

    deinit {
        socket.shutdown()
    }

    func send(_ control: HostMediaControl) async throws {
        guard control.isValid else { throw BrowserHostError.host(code: "invalidRequest", message: "bad media control") }
        let id = lastID.withLock { id in
            id += 1
            return id
        }
        try await socket.writeWhole(HostMediaCodec.control(control, id: id), gate: gate, stuckWriteLimit: stuckWriteLimit, now: now)
    }

    func close() async {
        socket.shutdown()
    }
}
