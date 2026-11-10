import PercolatorProtocol

extension DaemonServer {
    /// `terminal.subscribe` with a top-bit stream id (`TerminalData.reservedStreamFlag`).
    static let reservedStreamID = ProtocolError(code: .invalidRequest, message: "Stream ids with the top bit set are reserved")
}
