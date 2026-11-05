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
}

extension FrameTransport {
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

/// A base transport that holds cleartext messages small until a handshake on top of it completes
/// (an accepted `WebSocketTransport`). `SecureTransport` drives it; other transports ignore it.
protocol HandshakeGatedTransport: AnyObject {
    /// The handshake reads `messages` messages from this transport; after them, receiving pauses until
    /// `handshakeCompleted()`. Accepted transports are already started, so messages may have arrived before this call;
    /// the count is retroactive (messages already received count), which is what keeps pausing correct.
    func beginHandshake(receiving messages: Int)
    /// Lifts the pre-handshake message limit and resumes receiving.
    func handshakeCompleted()
}
