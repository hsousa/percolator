import Foundation
import PercolatorProtocol

extension DaemonClient {
    /// The terminal stream id after `id`: counts up from 1 to `0x3FFF_FFFF`, then wraps to 1. Never 0, never in the
    /// video range (`01…`) or the reserved range (top bit).
    static func nextTerminalStreamID(after id: UInt32) -> UInt32 {
        let next = id &+ 1
        return next == 0 || SimulatorWire.isVideoStream(next) || TerminalData.isReservedStream(next) ? 1 : next
    }
}
