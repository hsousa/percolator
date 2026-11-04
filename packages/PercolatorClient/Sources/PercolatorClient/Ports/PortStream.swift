import Foundation
import PercolatorProtocol
import Synchronization

/// How a port stream ended (`PortStream.endReason`).
public enum PortEnd: Sendable, Equatable {
    /// The target closed in order; everything it sent was delivered.
    case eof
    case error
    /// A flow-control bound was exceeded (by the daemon's frames or by held data before the answer).
    case limit
    case closedLocally
    case connectionLost

    public init(_ reason: PortCloseReason) {
        switch reason {
        case .eof: self = .eof
        case .error: self = .error
        case .limit: self = .limit
        }
    }
}

public enum PortStreamError: Error, Equatable, Sendable {
    case ended(PortEnd)
}

/// One tunnelled TCP stream to a port on the host's loopback (#259). Read it as an `AsyncSequence` of `Data` (ends at EOF
/// or on any end); `write` suspends while a window of upstream bytes is unacknowledged (never more than `window` in
/// flight), so a slow target slows the writer instead of growing memory; reading acks (the chunk last returned counts as
/// consumed at the next read, so a caller that writes each chunk before asking for the next only credits what it has
/// passed on). One reader and one writer at a time. `DaemonClient.openPort` makes these; the public `receive`/`end` are
/// how it (and a test opener) feed one.
public final class PortStream: Sendable {
    public let streamID: UInt32
    private let window: Int
    private let sendFrame: @Sendable (Frame) async throws -> Void
    private let requestClose: @Sendable (UInt32) async -> Void

    private struct State {
        var inbox: [Data] = []
        var inboxBytes = 0
        var reader: CheckedContinuation<Data?, Never>?
        var ended: PortEnd?
        /// Upstream bytes reserved (sent or being sent) and the daemon's highest ack of them (clamped to `sent`).
        var sent: UInt64 = 0
        var acked: UInt64 = 0
        var writers: [CheckedContinuation<Int, any Error>] = []
        /// Downstream bytes the reader consumed, the size of the chunk last handed out (consumed at the next read), and the
        /// last consumed total that went out as an ack (pure or piggybacked).
        var consumed: UInt64 = 0
        var pending = 0
        var lastAckSent: UInt64 = 0
    }
    private let state = Mutex(State())

    public init(
        streamID: UInt32, window: Int = PortWire.window,
        sendFrame: @escaping @Sendable (Frame) async throws -> Void, requestClose: @escaping @Sendable (UInt32) async -> Void
    ) {
        precondition(window > 0, "window must be positive")
        self.streamID = streamID
        self.window = window
        self.sendFrame = sendFrame
        self.requestClose = requestClose
    }

    public var endReason: PortEnd? { state.withLock { $0.ended } }
    /// True while a reader is suspended in `next()` (tests wait for it before waking the reader).
    var hasParkedReader: Bool { state.withLock { $0.reader != nil } }
    private var ackStep: UInt64 { UInt64(Swift.max(1, window / 4)) }

    // MARK: Feeding (DaemonClient)

    /// A data frame for this stream: raises the upstream ack (the highest seen, clamped to what was sent) and queues any
    /// bytes. False when the queue passed a window plus a chunk (the daemon breached the window): the stream is then ended
    /// `limit`. A frame for an ended stream is ignored (true).
    @discardableResult
    public func receive(_ data: TerminalData) -> Bool {
        var handOff: (CheckedContinuation<Data?, Never>, Data)?
        var woken: [CheckedContinuation<Int, any Error>] = []
        let overflow: Bool = state.withLock { s in
            guard s.ended == nil else { return false }
            if data.offset > s.acked, s.acked < s.sent {
                s.acked = Swift.min(data.offset, s.sent)
                woken = s.writers
                s.writers = []
            }
            guard !data.bytes.isEmpty else { return false }
            if let reader = s.reader {
                s.reader = nil
                s.pending = data.bytes.count
                handOff = (reader, data.bytes)
                return false
            }
            s.inbox.append(data.bytes)
            s.inboxBytes += data.bytes.count
            return s.inboxBytes > window + PortWire.maxChunk
        }
        // Woken writers look at the window again (0 = nothing reserved).
        for writer in woken { writer.resume(returning: 0) }
        if let (reader, bytes) = handOff { reader.resume(returning: bytes) }
        if overflow {
            end(.limit)
            return false
        }
        return true
    }

    /// Ends the stream (once). Bytes that already arrived stay readable unless the end is local or a breach; parked writers
    /// throw. True when this call ended it.
    @discardableResult
    public func end(_ reason: PortEnd) -> Bool {
        var reader: CheckedContinuation<Data?, Never>?
        var writers: [CheckedContinuation<Int, any Error>] = []
        let transitioned: Bool = state.withLock { s in
            guard s.ended == nil else { return false }
            s.ended = reason
            if reason == .closedLocally || reason == .limit {
                s.inbox.removeAll()
                s.inboxBytes = 0
            }
            reader = s.reader
            s.reader = nil
            writers = s.writers
            s.writers = []
            return true
        }
        reader?.resume(returning: nil)
        for writer in writers { writer.resume(throwing: PortStreamError.ended(reason)) }
        return transitioned
    }

    // MARK: Reading

    fileprivate func nextChunk() async -> Data? {
        let ack: UInt64? = state.withLock { s in
            s.consumed += UInt64(s.pending)
            s.pending = 0
            guard s.ended == nil, s.consumed - s.lastAckSent >= ackStep else { return nil }
            s.lastAckSent = s.consumed
            return s.consumed
        }
        if let ack {
            // Sent in line (not from a spawned task) so one reader's acks leave in order.
            try? await sendFrame(TerminalData(streamID: streamID, offset: ack, bytes: Data()).frame())
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let immediate: (done: Bool, data: Data?) = state.withLock { s in
                if !s.inbox.isEmpty {
                    let chunk = s.inbox.removeFirst()
                    s.inboxBytes -= chunk.count
                    s.pending = chunk.count
                    return (true, chunk)
                }
                if s.ended != nil { return (true, nil) }
                s.reader = continuation
                return (false, nil)
            }
            if immediate.done { continuation.resume(returning: immediate.data) }
        }
    }

    // MARK: Writing

    /// Sends `data` upstream in chunks of at most `PortWire.maxChunk`, never more than `window` unacknowledged: suspends
    /// while the window is full. Throws `PortStreamError.ended` once the stream has ended (also while parked, and when
    /// the transport fails: the stream then ends `connectionLost`); a cancelled send throws `CancellationError`.
    public func write(_ data: Data) async throws {
        var rest = data[...]
        while !rest.isEmpty {
            var granted = 0
            while granted == 0 { granted = try await reserve(Swift.min(rest.count, PortWire.maxChunk)) }
            let chunk = Data(rest.prefix(granted))
            rest = rest.dropFirst(granted)
            // Every data frame carries the consumed total: a piggybacked ack.
            let offset = state.withLock { s in
                s.lastAckSent = s.consumed
                return s.consumed
            }
            do {
                try await sendFrame(TerminalData(streamID: streamID, offset: offset, bytes: chunk).frame())
            } catch {
                // A send that fails ends the stream; a cancelled send is the caller's own cancellation, kept as is.
                end(.connectionLost)
                if error is CancellationError { throw error }
                throw PortStreamError.ended(endReason ?? .connectionLost)
            }
        }
    }

    /// Reserves up to `count` bytes of the window: the reserved count, or 0 when woken by an ack (look again).
    private func reserve(_ count: Int) async throws -> Int {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
            enum Next { case go(Int), fail(PortEnd), park }
            let next: Next = state.withLock { s in
                if let ended = s.ended { return .fail(ended) }
                let free = UInt64(window) - (s.sent - s.acked)
                if free > 0 {
                    let granted = Int(Swift.min(UInt64(count), free))
                    s.sent += UInt64(granted)
                    return .go(granted)
                }
                s.writers.append(continuation)
                return .park
            }
            switch next {
            case .go(let granted): continuation.resume(returning: granted)
            case .fail(let ended): continuation.resume(throwing: PortStreamError.ended(ended))
            case .park: break
            }
        }
    }

    // MARK: Closing

    /// Ends the stream and asks the daemon to close its socket (once; nothing goes out for a stream that already ended).
    public func close() async {
        guard end(.closedLocally) else { return }
        await requestClose(streamID)
    }
}

extension PortStream: AsyncSequence {
    public typealias Element = Data

    public struct AsyncIterator: AsyncIteratorProtocol {
        let stream: PortStream
        public mutating func next() async -> Data? { await stream.nextChunk() }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(stream: self) }
}
