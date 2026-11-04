import Foundation
import PercolatorProtocol

struct PortTunnelConfiguration: Sendable {
    var dialer: any PortDialing = NetworkPortDialer()
    var limits = PortTunnel.Limits()
}

/// One connection's port streams (#259): `port.open` dials the host's own loopback, two pumps move bytes, a credit window
/// per direction bounds memory (`PortWire`). An actor; sockets and the connection's `send` are the only suspension points.
actor PortTunnel {
    struct Limits: Sendable {
        var maxStreams = PortWire.maxStreams
        var chunk = PortWire.maxChunk
        var window = PortWire.window
        var dialTimeout: Duration = .seconds(3)
        /// A down frame smaller than this is followed by `smallFramePause` before the next socket read, so the target's
        /// small writes coalesce in the kernel: a stream sends at most ~1000 frames/s whatever its write sizes (the
        /// receiver's frame buffer, `FramedConnection.defaultFrameCapacity`, counts frames, not bytes). Bulk frames never wait.
        var smallFrame = 16 * 1024
        var smallFramePause: Duration = .milliseconds(1)
        /// The pause itself (a seam: tests record it or make it free).
        var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
        var ackStep: Int { max(1, window / 4) }
    }

    /// One stream. Only touched from the actor.
    private final class Pipe {
        let socket: any PortSocket
        let upstream: AsyncStream<Data>
        let upstreamFeed: AsyncStream<Data>.Continuation
        /// Downstream bytes sent / acked by the client; upstream bytes written to the socket / acked to the client.
        var sent: UInt64 = 0
        var acked: UInt64 = 0
        var written: UInt64 = 0
        var lastAck: UInt64 = 0
        var queued = 0
        var windowWaiter: CheckedContinuation<Void, Never>?
        var tasks: [Task<Void, Never>] = []

        init(socket: any PortSocket) {
            self.socket = socket
            (upstream, upstreamFeed) = AsyncStream.makeStream(of: Data.self)
        }
    }

    private let dialer: any PortDialing
    private let limits: Limits
    private let sendFrame: @Sendable (Frame) async throws -> Void
    private var pipes: [UInt32: Pipe] = [:]
    private var dialsInFlight = 0
    private var nextLocal: UInt32 = 0
    private var isShutdown = false

    init(dialer: any PortDialing, limits: Limits, send: @escaping @Sendable (Frame) async throws -> Void) {
        self.dialer = dialer
        self.limits = limits
        sendFrame = send
    }

    var streamCount: Int { pipes.count }

    // MARK: Requests

    /// Dials `127.0.0.1:port`, then `[::1]:port` after any failure of the first dial (refusal or `dialTimeout`). The
    /// stream sends nothing until `begin`.
    func open(port: UInt16) async -> Result<UInt32, ProtocolError> {
        guard port != 0 else { return .failure(ProtocolError(code: .invalidRequest, message: "Port 0 can't be opened")) }
        guard !isShutdown else { return .failure(ProtocolError(code: .internalError, message: "The connection is closing")) }
        guard pipes.count + dialsInFlight < limits.maxStreams else {
            return .failure(ProtocolError(code: .portLimit, message: "At most \(limits.maxStreams) port streams per connection"))
        }
        dialsInFlight += 1
        let socket = await dial(port)
        dialsInFlight -= 1
        guard let socket else {
            return .failure(ProtocolError(code: .portRefused, message: "Nothing is listening on localhost:\(port) on this host"))
        }
        guard !isShutdown else {
            socket.cancel()
            return .failure(ProtocolError(code: .internalError, message: "The connection is closing"))
        }
        let id = allocateID()
        pipes[id] = Pipe(socket: socket)
        return .success(id)
    }

    private func dial(_ port: UInt16) async -> (any PortSocket)? {
        for address in LoopbackAddress.allCases {
            if let socket = try? await dialer.dial(port: port, address: address, timeout: limits.dialTimeout) { return socket }
        }
        return nil
    }

    private func allocateID() -> UInt32 {
        repeat {
            nextLocal = nextLocal >= 0x7FFF_FFFF ? 1 : nextLocal + 1
        } while pipes[PortWire.streamFlag | nextLocal] != nil
        return PortWire.streamFlag | nextLocal
    }

    /// Starts the pumps; the server calls it after the `port.open` answer went out.
    func begin(_ id: UInt32) {
        guard let pipe = pipes[id], pipe.tasks.isEmpty else { return }
        let upstream = pipe.upstream
        pipe.tasks = [
            Task { await self.pumpDown(id) },
            Task { await self.pumpUp(id, upstream) },
        ]
    }

    /// The client asked: no notice goes back.
    func close(_ id: UInt32) { _ = remove(id) }

    /// The connection ended: every socket and task goes, no notices (nobody is listening).
    func shutdown() {
        isShutdown = true
        for id in Array(pipes.keys) { _ = remove(id) }
    }

    /// A data frame of a port stream from the client: an ack (its `offset`) and/or upstream bytes. Unknown ids are
    /// ignored (the two ends race a close). Never waits on the connection: the server's read loop calls it.
    func receive(_ data: TerminalData) {
        guard let pipe = pipes[data.streamID] else { return }
        let ack = min(data.offset, pipe.sent)
        if ack > pipe.acked {
            pipe.acked = ack
            pipe.windowWaiter?.resume()
            pipe.windowWaiter = nil
        }
        guard !data.bytes.isEmpty else { return }
        pipe.queued += data.bytes.count
        guard pipe.queued <= limits.window + limits.chunk else {
            // The notice goes off the read loop: a client that stopped reading must not hold up its reads.
            guard remove(data.streamID) else { return }
            let notice = Envelope.portClosed(PortClosed(streamID: data.streamID, reason: .limit))
            Task { [sendFrame] in try? await sendFrame(try notice.frame()) }
            return
        }
        pipe.upstreamFeed.yield(data.bytes)
    }

    // MARK: Pumps

    private func pumpDown(_ id: UInt32) async {
        while await awaitWindow(id) {
            guard let socket = pipes[id]?.socket else { return }
            let chunk: Data?
            do {
                chunk = try await socket.receive(maxLength: limits.chunk)
            } catch {
                await end(id, notify: .error)
                return
            }
            guard let chunk else {
                await end(id, notify: .eof)
                return
            }
            guard let pipe = pipes[id] else { return }
            pipe.sent += UInt64(chunk.count)
            let frame = TerminalData(streamID: id, offset: pipe.written, bytes: chunk).frame()
            // The next read waits for this send: a client that stopped reading stalls the stream, not memory.
            do { try await sendFrame(frame) } catch { return }
            // Pacing: a chatty target writing tiny pieces must not flood the connection with frames.
            if limits.smallFrame > chunk.count, limits.smallFramePause > .zero { await limits.pause(limits.smallFramePause) }
        }
    }

    /// Waits while a window of bytes is unacked; false once the stream is gone.
    private func awaitWindow(_ id: UInt32) async -> Bool {
        while let pipe = pipes[id], pipe.sent &- pipe.acked >= UInt64(limits.window) {
            await withCheckedContinuation { pipe.windowWaiter = $0 }
        }
        return pipes[id] != nil
    }

    private func pumpUp(_ id: UInt32, _ stream: AsyncStream<Data>) async {
        for await chunk in stream {
            guard let socket = pipes[id]?.socket else { return }
            do {
                try await socket.send(chunk)
            } catch {
                await end(id, notify: .error)
                return
            }
            guard let pipe = pipes[id] else { return }
            pipe.queued -= chunk.count
            pipe.written += UInt64(chunk.count)
            if pipe.written - pipe.lastAck >= UInt64(limits.ackStep) {
                pipe.lastAck = pipe.written
                try? await sendFrame(TerminalData(streamID: id, offset: pipe.written, bytes: Data()).frame())
            }
        }
    }

    // MARK: Teardown

    /// Forgets the stream and everything behind it. False when it was already gone.
    private func remove(_ id: UInt32) -> Bool {
        guard let pipe = pipes.removeValue(forKey: id) else { return false }
        pipe.socket.cancel()
        pipe.upstreamFeed.finish()
        for task in pipe.tasks { task.cancel() }
        pipe.windowWaiter?.resume()
        pipe.windowWaiter = nil
        return true
    }

    /// The daemon ends the stream on its own: tears it down and tells the client why (once).
    private func end(_ id: UInt32, notify reason: PortCloseReason) async {
        guard remove(id) else { return }
        try? await sendFrame(Envelope.portClosed(PortClosed(streamID: id, reason: reason)).frame())
    }
}
