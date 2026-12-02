import Foundation

/// A bidirectional stream of Percolator frames: a Unix socket, a WebSocket, or a test double.
public protocol FrameTransport: Sendable {
    var frames: AsyncThrowingStream<Frame, any Error> { get }
    /// Begins delivering `frames` once the transport is ready. The server calls it for every adopted transport,
    /// so implementations must tolerate `start()` on a connection that is already ready (or already started).
    func start() async throws
    func send(_ frame: Frame) async throws
    func cancel()
    /// Largest `Frame.payload` this transport can carry (an encrypted one loses its tag and header bytes).
    var maxPayloadLength: Int { get }
    /// Whether the peer still answers (#842): pings it and waits `LinkLiveness.probeDeadline` for any sign of life. False
    /// means the link is silently dead and the transport has ended. Local and test transports can't go silent: true.
    func checkAlive() async -> Bool
    /// Whether the liveness watchdog ignores the peer's silence (#1196: a phone that reported `background` is suspended
    /// and can't answer pings). Off again, the silent deadline starts over. Transports that can't go silent ignore it.
    func tolerateSilence(_ tolerated: Bool)
}

extension FrameTransport {
    public func checkAlive() async -> Bool { true }

    public func tolerateSilence(_ tolerated: Bool) {}

    public var maxPayloadLength: Int { FrameCodec.maxFrameLength - 1 }
}

extension FramedConnection: FrameTransport {}

extension FrameCodec {
    /// Tag byte + payload, for message-framed transports. Throws `frameTooLarge`.
    public static func encodeBody(_ frame: Frame) throws -> Data {
        let length = 1 + frame.payload.count
        guard length <= maxFrameLength else { throw FrameError.frameTooLarge(length) }
        var data = Data(capacity: length)
        data.append(frame.kind.rawValue)
        data.append(frame.payload)
        return data
    }

    /// Inverse of `encodeBody`; throws `emptyFrame`, `frameTooLarge`, `unknownKind`.
    public static func decodeBody(_ data: Data) throws -> Frame {
        guard !data.isEmpty else { throw FrameError.emptyFrame }
        guard data.count <= maxFrameLength else { throw FrameError.frameTooLarge(data.count) }
        let first = data[data.startIndex]
        guard let kind = FrameKind(rawValue: first) else { throw FrameError.unknownKind(first) }
        return Frame(kind: kind, payload: Data(data.dropFirst()))
    }
}

/// A base transport that holds cleartext messages small until a handshake on top of it completes, then caps messages
/// and unread bytes until the device is admitted (an accepted `WebSocketTransport`, #525). `SecureTransport` drives it;
/// other transports ignore it.
protocol HandshakeGatedTransport: AnyObject {
    /// Whether it holds caps until `admit()` (an accepted connection); `SecureTransport` caps its own unread bytes then.
    var capsUntilAdmitted: Bool { get }
    /// The handshake reads `messages` messages from this transport; after them, receiving pauses until
    /// `handshakeCompleted()`. Accepted transports are already started, so messages may have arrived before this call;
    /// the count is retroactive (messages already received count), which is what keeps pausing correct.
    func beginHandshake(receiving messages: Int)
    /// Swaps the pre-handshake message limit for the unadmitted one and resumes receiving.
    func handshakeCompleted()
    /// Lifts every cap: the device on top was admitted.
    func admit()
}

/// The bytes of frames a stream holds that its consumer hasn't read yet, from what `yield` reports: the stream holds
/// `capacity - remaining` frames, the newest ones.
struct UnreadBytes {
    private var sizes: [Int] = []
    private var head = 0
    private(set) var total = 0

    /// Records a yielded frame of `size` bytes and returns the unread total.
    mutating func yielded<T, E: Error>(_ size: Int, result: AsyncThrowingStream<T, E>.Continuation.YieldResult, capacity: Int) -> Int {
        guard case .enqueued(let remaining) = result else { return total }
        sizes.append(size)
        total += size
        let queued = capacity - remaining
        while sizes.count - head > queued {
            total -= sizes[head]
            head += 1
        }
        if head > 64, head * 2 > sizes.count {
            sizes.removeFirst(head)
            head = 0
        }
        return total
    }
}
