import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// `port.open`, off the read loop (the dial may take a while): answers, and only after the answer goes out starts the
    /// stream's pumps, so the answer always precedes its frames. A failed answer closes the stream.
    static func openPort(_ params: PortOpenParams, requestID: UInt64, tunnel: PortTunnel, on connection: any FrameTransport) async {
        switch await tunnel.open(port: params.port) {
        case .success(let streamID):
            do {
                try await send(.portOpened(PortOpened(streamID: streamID)), id: requestID, on: connection)
            } catch {
                await tunnel.close(streamID)
                return
            }
            await tunnel.begin(streamID)
        case .failure(let error):
            _ = try? await send(.failure(error), id: requestID, on: connection)
        }
    }

    static let reservedStreamID = ProtocolError(
        code: .invalidRequest, message: "Stream ids with the top bit set are reserved for port streams"
    )
}
