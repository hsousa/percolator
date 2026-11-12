import Darwin
import Foundation
import PercolatorProtocol
import Synchronization

/// An accepted local socket speaking Percolator frames (#500): the daemon side of every local connection, since the
/// listener accepts with POSIX calls to read the peer pid. Same contract as `FramedConnection`: reading starts at the first
/// `start()` (later ones return), unread frames past `frameCapacity` end `frames` with `receiveBufferOverflow` and close
/// the socket, `cancel()` closes it and ends `frames` (a start after it throws), and `send` doesn't observe cancellation.
///
/// Non-blocking descriptor + dispatch sources, no `DispatchIO`: its internal queues answered late under load (a response
/// read > 200 ms after it was sent). A send writes on the caller's thread while the socket has room; only the rest waits
/// for the write source. Bytes leave in `send` order.
final class SocketTransport: FrameTransport, @unchecked Sendable {
    private let fd: Int32
    /// Runs both sources' handlers; confines `decoder`.
    private let queue = DispatchQueue(label: "percolator.socket-transport", qos: .userInitiated)
    private let reads: any DispatchSourceRead
    private let writes: any DispatchSourceWrite
    private var decoder = FrameDecoder()

    private enum SourceState { case inactive, running, suspended }
    private struct Waiter {
        /// `State.written` at which this send's last byte is out.
        var end: Int
        var continuation: CheckedContinuation<Void, any Error>
    }
    private struct State {
        var started = false
        var closed = false
        var reads = SourceState.inactive
        var writes = SourceState.inactive
        /// Bytes queued but not yet written, from `pending[offset...]`.
        var pending = Data()
        var offset = 0
        /// Bytes written since the start; `Waiter.end` is on this scale.
        var written = 0
        var waiters: [Waiter] = []
    }
    private let state = Mutex(State())
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    let frames: AsyncThrowingStream<Frame, any Error>

    /// Takes ownership of the connected socket `fd` (made non-blocking): closed once the transport is cancelled.
    init(fd: Int32, frameCapacity: Int = FramedConnection.defaultFrameCapacity) {
        precondition(frameCapacity > 0, "frameCapacity must be positive")
        self.fd = fd
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        (frames, continuation) = AsyncThrowingStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(frameCapacity))
        reads = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writes = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        // The descriptor closes once neither source can touch it.
        let remaining = Countdown(2)
        let release: @Sendable () -> Void = {
            if remaining.tick() { close(fd) }
        }
        reads.setCancelHandler(handler: release)
        writes.setCancelHandler(handler: release)
        reads.setEventHandler { [weak self] in self?.readable() }
        writes.setEventHandler { [weak self] in self?.writable() }
    }

    func start() async throws {
        let begin = try state.withLock { state -> Bool in
            if state.closed { throw CancellationError() }
            guard !state.started else { return false }
            state.started = true
            state.reads = .running
            return true
        }
        if begin { reads.activate() }
    }

    private func readable() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                do {
                    for frame in try decoder.append(Data(buffer[0 ..< count])) {
                        if case .dropped = continuation.yield(frame) { throw FramedConnectionError.receiveBufferOverflow }
                    }
                } catch {
                    end(throwing: error)
                    return
                }
                continue
            }
            if count == 0 {
                end(throwing: nil)
                return
            }
            switch errno {
            case EINTR: continue
            case EAGAIN: return
            default:
                end(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
                return
            }
        }
    }

    /// The peer closed (`error` nil) or reading failed: end `frames`, then the connection.
    private func end(throwing error: (any Error)?) {
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        cancel()
    }

    func send(_ frame: Frame) async throws {
        let bytes = try FrameCodec.encode(frame)
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
            enum Outcome { case sent, wait, failed(any Error) }
            let (outcome, finished) = state.withLock { state -> (Outcome, [Waiter]) in
                guard !state.closed else { return (.failed(POSIXError(.ECANCELED)), []) }
                let end = state.written + (state.pending.count - state.offset) + bytes.count
                state.pending.append(bytes)
                state.waiters.append(Waiter(end: end, continuation: sent))
                // An armed write source flushes the queue when the socket has room again.
                guard state.writes != .running else { return (.wait, []) }
                return (.wait, flush(&state))
            }
            if case .failed(let error) = outcome { sent.resume(throwing: error) }
            settle(finished)
        }
    }

    private func writable() {
        let finished = state.withLock { flush(&$0) }
        settle(finished)
    }

    /// Writes what is pending until done or the socket is full; returns the sends now complete (or all, failed, on an
    /// error). Arms the write source while bytes remain, disarms it when none do. Called with `state` locked.
    private func flush(_ state: inout State) -> [Waiter] {
        while state.offset < state.pending.count {
            let count = state.pending.withUnsafeBytes { bytes in
                write(fd, bytes.baseAddress! + state.offset, bytes.count - state.offset)
            }
            if count > 0 {
                state.offset += count
                state.written += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN {
                arm(&state)
                return complete(&state)
            }
            // A dead peer: every waiting send fails, and the connection ends with it.
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            let failed = state.waiters
            state.waiters = []
            queue.async { [weak self] in self?.end(throwing: error) }
            return failed.map { Waiter(end: -1, continuation: $0.continuation) }
        }
        state.pending = Data()
        state.offset = 0
        if state.writes == .running {
            writes.suspend()
            state.writes = .suspended
        }
        return complete(&state)
    }

    private func arm(_ state: inout State) {
        switch state.writes {
        case .inactive: writes.activate()
        case .suspended: writes.resume()
        case .running: return
        }
        state.writes = .running
    }

    /// Removes and returns the sends whose last byte is written.
    private func complete(_ state: inout State) -> [Waiter] {
        let written = state.written
        let done = state.waiters.prefix { $0.end <= written }
        state.waiters.removeFirst(done.count)
        // Trim what was written so `pending` doesn't grow without bound behind a slow peer.
        if state.offset > 1 << 20 {
            state.pending.removeFirst(state.offset)
            state.offset = 0
        }
        return Array(done)
    }

    /// Resumes finished sends (end -1 = failed) outside the lock.
    private func settle(_ waiters: [Waiter]) {
        for waiter in waiters {
            if waiter.end < 0 {
                waiter.continuation.resume(throwing: POSIXError(.EPIPE))
            } else {
                waiter.continuation.resume()
            }
        }
    }

    /// Stops reading and writing (a waiting `send` fails) and closes the socket. Safe to call more than once.
    func cancel() {
        let cancelled = state.withLock { state -> (reads: SourceState, writes: SourceState, waiters: [Waiter])? in
            guard !state.closed else { return nil }
            state.closed = true
            defer { state.waiters = [] }
            return (state.reads, state.writes, state.waiters)
        }
        guard let cancelled else { return }
        // The peer sees the end now, whatever the sources still hold.
        shutdown(fd, SHUT_RDWR)
        // A cancelled source must be running for its cancel handler (which closes the descriptor) to run.
        reads.cancel()
        if cancelled.reads == .inactive { reads.activate() }
        writes.cancel()
        switch cancelled.writes {
        case .inactive: writes.activate()
        case .suspended: writes.resume()
        case .running: break
        }
        continuation.finish()
        for waiter in cancelled.waiters { waiter.continuation.resume(throwing: POSIXError(.ECANCELED)) }
    }

    deinit {
        cancel()
    }
}

/// Counts down from `count`; `tick` is true exactly once, at zero.
private final class Countdown: Sendable {
    private let remaining: Atomic<Int>

    init(_ count: Int) {
        remaining = Atomic(count)
    }

    func tick() -> Bool {
        remaining.subtract(1, ordering: .acquiringAndReleasing).newValue == 0
    }
}
