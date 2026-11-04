import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorCore

/// A lock around a value, shareable by `@Sendable` closures (a bare `Mutex` can't be captured).
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { mutex.withLock { body(&$0) } }
}

/// A scriptable target socket for `PortTunnel`: feed it bytes/EOF/an error, hold its writes, or make it an endless source.
final class FakePortSocket: PortSocket, Sendable {
    private struct State {
        var queue: [Result<Data?, any Error>] = []
        var waiter: CheckedContinuation<Data?, any Error>?
        var written: [Data] = []
        var receiveLimits: [Int] = []
        var cancelled = false
        var holdWrites = false
        var writeWaiters: [CheckedContinuation<Bool, Never>] = []
        var endlessFill: UInt8?
        var endlessSize: Int?
        var failingWrites = false
    }
    private let state = Mutex(State())

    /// Bytes the tunnel may read next.
    func feed(_ data: Data) { deliver(.success(data)) }
    /// The target closes in order.
    func finish() { deliver(.success(nil)) }
    func fail() { deliver(.failure(PortDialError.refused)) }
    /// Every read returns `maxLength` bytes of `fill` at once (at most `size` when given: a target writing tiny pieces).
    func streamEndlessly(fill: UInt8 = 0x61, size: Int? = nil) {
        state.withLock { $0.endlessFill = fill; $0.endlessSize = size }
    }
    /// Every later write throws (a broken pipe), though the socket was never cancelled.
    func failWrites() { state.withLock { $0.failingWrites = true } }
    func holdWrites() { state.withLock { $0.holdWrites = true } }
    func releaseWrites() {
        let waiters = state.withLock { s -> [CheckedContinuation<Bool, Never>] in
            s.holdWrites = false
            defer { s.writeWaiters = [] }
            return s.writeWaiters
        }
        for waiter in waiters { waiter.resume(returning: true) }
    }

    var written: Data { state.withLock { $0.written.reduce(into: Data()) { $0.append($1) } } }
    var receiveLimits: [Int] { state.withLock { $0.receiveLimits } }
    var receiveCount: Int { state.withLock { $0.receiveLimits.count } }
    var isCancelled: Bool { state.withLock { $0.cancelled } }

    private func deliver(_ result: Result<Data?, any Error>) {
        let waiter = state.withLock { s -> CheckedContinuation<Data?, any Error>? in
            if let waiter = s.waiter {
                s.waiter = nil
                return waiter
            }
            s.queue.append(result)
            return nil
        }
        waiter?.resume(with: result)
    }

    func receive(maxLength: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
            let immediate: Result<Data?, any Error>? = state.withLock { s in
                s.receiveLimits.append(maxLength)
                if s.cancelled { return .failure(CancellationError()) }
                if let fill = s.endlessFill { return .success(Data(repeating: fill, count: min(maxLength, s.endlessSize ?? maxLength))) }
                if !s.queue.isEmpty { return s.queue.removeFirst() }
                s.waiter = continuation
                return nil
            }
            if let immediate { continuation.resume(with: immediate) }
        }
    }

    func send(_ data: Data) async throws {
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let parked = state.withLock { s -> Bool in
                guard s.holdWrites, !s.cancelled else { return false }
                s.writeWaiters.append(continuation)
                return true
            }
            if !parked { continuation.resume(returning: false) }
        }
        try state.withLock { s in
            if s.cancelled { throw CancellationError() }
            if s.failingWrites { throw PortDialError.refused }
            s.written.append(data)
        }
    }

    func cancel() {
        let (waiter, writers) = state.withLock { s -> (CheckedContinuation<Data?, any Error>?, [CheckedContinuation<Bool, Never>]) in
            s.cancelled = true
            defer { s.waiter = nil; s.writeWaiters = [] }
            return (s.waiter, s.writeWaiters)
        }
        waiter?.resume(throwing: CancellationError())
        for writer in writers { writer.resume(returning: true) }
    }
}

/// Hands out fake sockets per (port, address) and records every dial attempt in order. A dial with no socket queued is refused.
final class FakePortDialer: PortDialing, Sendable {
    struct Attempt: Equatable, Sendable { var port: UInt16; var address: LoopbackAddress }
    private struct State {
        var sockets: [UInt16: [LoopbackAddress: [FakePortSocket]]] = [:]
        var attempts: [Attempt] = []
    }
    private let state = Mutex(State())
    /// When set, every dial records its attempt, then waits for the gate before it answers.
    private let gate: Gate?

    init(gate: Gate? = nil) { self.gate = gate }

    /// The socket the next dial of `port` on `address` returns.
    @discardableResult
    func serve(port: UInt16, on address: LoopbackAddress = .ipv4, socket: FakePortSocket = FakePortSocket()) -> FakePortSocket {
        state.withLock { $0.sockets[port, default: [:]][address, default: []].append(socket) }
        return socket
    }

    var attempts: [Attempt] { state.withLock { $0.attempts } }

    func dial(port: UInt16, address: LoopbackAddress, timeout: Duration) async throws -> any PortSocket {
        let socket: FakePortSocket? = state.withLock { s in
            s.attempts.append(Attempt(port: port, address: address))
            guard var queue = s.sockets[port]?[address], !queue.isEmpty else { return nil }
            let socket = queue.removeFirst()
            s.sockets[port]?[address] = queue
            return socket
        }
        await gate?.wait()
        guard let socket else { throw PortDialError.refused }
        return socket
    }
}

/// Holds this end's data-frame sends until opened (control frames pass), so a test can tell "the next read waited for the send".
final class DataGatedTransport: FrameTransport, Sendable {
    private let base: any FrameTransport
    let gate = Gate()
    var frames: AsyncThrowingStream<Frame, any Error> { base.frames }
    init(_ base: any FrameTransport) { self.base = base }
    func start() async throws { try await base.start() }
    func cancel() { base.cancel() }
    func send(_ frame: Frame) async throws {
        if frame.kind == .data { await gate.wait() }
        try await base.send(frame)
    }
}

/// What a `PortPeer` reads off the wire.
enum PortIncoming: Equatable {
    case data(TerminalData)
    case closed(PortClosed)
    case response(UInt64, Response)
}

/// A client end speaking raw frames to a `DaemonServer` over loopback: requests, data frames and port notices.
final class PortPeer {
    let transport: any FrameTransport
    private var iterator: AsyncThrowingStream<Frame, any Error>.AsyncIterator
    private var nextID: UInt64 = 1
    private var buffered: [PortIncoming] = []

    init(_ transport: any FrameTransport) {
        self.transport = transport
        iterator = transport.frames.makeAsyncIterator()
    }

    /// A local connection to `server` that said hello (the `GatedHandler` answers it); `wrap` decorates the server's end.
    static func connect(
        to server: DaemonServer, kind: ConnectionKind = .local, wrap: (LoopbackTransport) -> any FrameTransport = { $0 }
    ) async throws -> PortPeer {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(wrap(served), kind: kind)
        let peer = PortPeer(client)
        guard case .welcome = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            throw PeerError.unexpected("no welcome")
        }
        return peer
    }

    private func readOne() async -> PortIncoming? {
        while let frame = try? await iterator.next() {
            if frame.kind == .data, let data = TerminalData(frame: frame) { return .data(data) }
            guard frame.kind == .control, let envelope = try? Envelope(frame: frame) else { continue }
            switch envelope {
            case .response(let id, let response): return .response(id, response)
            case .portClosed(let closed): return .closed(closed)
            default: continue
            }
        }
        return nil
    }

    /// The next frame this peer cares about (earlier ones set aside by `request` first); nil once the connection is closed.
    func next() async -> PortIncoming? {
        if !buffered.isEmpty { return buffered.removeFirst() }
        return await readOne()
    }

    func send(_ request: Request) async throws -> UInt64 {
        let id = nextID
        nextID += 1
        try await transport.send(Envelope.request(id: id, request).frame())
        return id
    }

    /// The request's answer; data frames and notices that arrive first are kept for `next()`.
    func request(_ request: Request) async throws -> Response {
        let id = try await send(request)
        while let incoming = await readOne() {
            if case .response(let answered, let response) = incoming, answered == id { return response }
            buffered.append(incoming)
        }
        throw PeerError.unexpected("connection closed before the answer")
    }

    /// `port.open`, returning the stream id or the failure.
    func open(_ port: UInt16) async throws -> Result<UInt32, ProtocolError> {
        switch try await request(.portOpen(PortOpenParams(port: port))) {
        case .portOpened(let opened): return .success(opened.streamID)
        case .failure(let error): return .failure(error)
        default: throw PeerError.unexpected("unexpected answer")
        }
    }

    func sendData(_ streamID: UInt32, offset: UInt64 = 0, _ bytes: Data) async throws {
        try await transport.send(TerminalData(streamID: streamID, offset: offset, bytes: bytes).frame())
    }

    /// Reads data frames of `streamID` until `count` payload bytes arrived; returns the bytes, the largest frame payload and the last `offset`.
    /// Other streams' data frames are set aside for a later read (streams pump independently: their frames interleave in any order).
    func readBytes(_ streamID: UInt32, count: Int) async -> (bytes: Data, largest: Int, lastOffset: UInt64) {
        var bytes = Data()
        var largest = 0
        var last: UInt64 = 0
        var otherStreams: [PortIncoming] = []
        defer { buffered = otherStreams + buffered }
        while bytes.count < count, let incoming = await next() {
            guard case .data(let data) = incoming else { continue }
            guard data.streamID == streamID else {
                otherStreams.append(incoming)
                continue
            }
            bytes.append(data.bytes)
            largest = max(largest, data.bytes.count)
            last = max(last, data.offset)
        }
        return (bytes, largest, last)
    }

    /// Frames `request` set aside that `next()` has not returned yet.
    var bufferedCount: Int { buffered.count }

    func close() { transport.cancel() }
}
