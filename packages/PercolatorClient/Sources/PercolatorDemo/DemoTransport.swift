import Foundation
import PercolatorProtocol

/// The client's end of the demo connection: what the stand-in daemon sends arrives as `frames`; what the client sends
/// goes straight to the daemon's inbox. No socket, no encryption: the frames are the real wire's.
final class DemoTransport: FrameTransport, Sendable {
    let frames: AsyncThrowingStream<Frame, any Error>
    private let inbound: AsyncThrowingStream<Frame, any Error>.Continuation
    private let toDaemon: @Sendable (Frame) -> Void
    private let onCancel: @Sendable () -> Void

    /// - Parameters:
    ///   - toDaemon: where the client's frames go (the daemon's inbox).
    ///   - onCancel: the client closed the connection: the daemon stops.
    init(toDaemon: @escaping @Sendable (Frame) -> Void, onCancel: @escaping @Sendable () -> Void) {
        (frames, inbound) = AsyncThrowingStream.makeStream(of: Frame.self, throwing: (any Error).self)
        self.toDaemon = toDaemon
        self.onCancel = onCancel
    }

    /// The daemon's way to the client.
    func deliver(_ frame: Frame) { inbound.yield(frame) }

    /// The connection ends (the daemon shut down).
    func finish() { inbound.finish() }

    var maxPayloadLength: Int { FrameCodec.maxFrameLength - 1 }

    func start() async throws {}

    func send(_ frame: Frame) async throws { toDaemon(frame) }

    func cancel() {
        inbound.finish()
        onCancel()
    }

    func checkAlive() async -> Bool { true }
}
