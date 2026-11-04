import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

/// A TCP target on `127.0.0.1` that accepts one connection and writes `count` bytes one `write(2)` at a time (a chatty
/// SSE/log/HMR target at its worst), byte `i` = `i % 251`, then closes. Blocking POSIX calls on its own thread.
final class TrickleTarget: Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let written = Mutex(0)
    var bytesWritten: Int { written.withLock { $0 } }

    static func expected(_ count: Int) -> Data { Data((0..<count).map { UInt8($0 % 251) }) }

    init(count: Int, gap: useconds_t = 20) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 1) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        listenFD = fd
        let thread = Thread { [self] in self.serve(count: count, gap: gap) }
        thread.start()
    }

    private func serve(count: Int, gap: useconds_t) {
        let client = accept(listenFD, nil, nil)
        close(listenFD)
        guard client >= 0 else { return }
        var one: Int32 = 1
        setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        // A peer gone mid-trickle must fail the write, not kill the test process.
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        for index in 0..<count {
            var byte = UInt8(index % 251)
            guard write(client, &byte, 1) == 1 else { break }
            written.withLock { $0 += 1 }
            if gap > 0 { usleep(gap) }
        }
        close(client)
    }
}

/// The client's end with its read loop gateable: while held, no frame reaches the reader, so frames pile up in the
/// wrapped connection's bounded receive buffer (`FramedConnection.defaultFrameCapacity`), as a stalled read loop would.
final class ReadGatedTransport: FrameTransport, Sendable {
    private struct State {
        var held = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var failure: String?
        var dataFrames = 0
    }
    private let base: any FrameTransport
    private let state = Mutex(State())
    let frames: AsyncThrowingStream<Frame, any Error>

    /// Why the wrapped connection's frames ended with an error (e.g. `receiveBufferOverflow`), if they did.
    var failure: String? { state.withLock { $0.failure } }
    var dataFrames: Int { state.withLock { $0.dataFrames } }

    init(_ base: any FrameTransport) {
        self.base = base
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Frame.self)
        frames = stream
        let source = base.frames
        Task { [weak self] in
            do {
                for try await frame in source {
                    await self?.passGate()
                    if frame.kind == .data { self?.state.withLock { $0.dataFrames += 1 } }
                    continuation.yield(frame)
                }
                continuation.finish()
            } catch {
                self?.state.withLock { $0.failure = "\(error)" }
                continuation.finish(throwing: error)
            }
        }
    }

    func hold() { state.withLock { $0.held = true } }
    func release() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.held = false
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func passGate() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let parked = state.withLock { s -> Bool in
                guard s.held else { return false }
                s.waiters.append(continuation)
                return true
            }
            if !parked { continuation.resume() }
        }
    }

    func start() async throws { try await base.start() }
    func cancel() { base.cancel() }
    func send(_ frame: Frame) async throws { try await base.send(frame) }
}
