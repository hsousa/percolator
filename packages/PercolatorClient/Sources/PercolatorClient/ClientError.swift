import Foundation
import PercolatorProtocol

public enum ClientError: Error, Equatable, Sendable {
    case connectionClosed
    case unexpectedResponse
    case eventBufferOverflow
    /// `sendInput` for a terminal this connection has no stream for.
    case notSubscribed
    /// The input queue is full; the daemon (or the link) is not keeping up.
    case inputBackpressure
}

public enum TerminalEvent: Sendable, Equatable {
    /// Contiguous, deduplicated bytes: replay first, then live.
    case output(Data)
    /// `.exited`, `.closed` and `.overflow` end the stream; `.inputDropped` does not. After `.inputDropped` the daemon
    /// discards all further input to that terminal until the client resubscribes (or unsubscribes): resubscribe to recover.
    case ended(TerminalNoticeKind)
}
