import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

/// A `PortTunnelOpening` without a daemon: every stream echoes what is written to it (acks as the daemon would), a port
/// can be refused, and `dropAll()` plays a lost host connection (open streams end `connectionLost`, later opens throw
/// `ClientError.connectionClosed`, as a closed `DaemonClient` does).
final class EchoTunnel: PortTunnelOpening, Sendable {
    private struct State {
        var next: UInt32 = 0
        var refused: Set<UInt16> = []
        var streams: [PortStream] = []
        var opened: [UInt16] = []
        var dropped = false
    }
    private let state = Mutex(State())

    func refuse(_ port: UInt16) { state.withLock { _ = $0.refused.insert(port) } }
    func accept(_ port: UInt16) { state.withLock { _ = $0.refused.remove(port) } }
    var opened: [UInt16] { state.withLock { $0.opened } }
    func dropAll() {
        let streams = state.withLock { s -> [PortStream] in
            defer { s.streams = [] }
            s.dropped = true
            return s.streams
        }
        for stream in streams { stream.end(.connectionLost) }
    }

    func openPort(_ port: UInt16) async throws -> PortStream {
        let (id, refused, dropped): (UInt32, Bool, Bool) = state.withLock { s in
            s.opened.append(port)
            s.next += 1
            return (PortWire.streamFlag | s.next, s.refused.contains(port), s.dropped)
        }
        if dropped { throw ClientError.connectionClosed }
        if refused { throw ProtocolError(code: .portRefused, message: "Nothing is listening on localhost:\(port)") }
        let box = Locked<PortStream?>(nil)
        let total = Locked<UInt64>(0)
        let stream = PortStream(streamID: id, sendFrame: { frame in
            guard let data = TerminalData(frame: frame), !data.bytes.isEmpty else { return }
            let sum = total.withLock { value -> UInt64 in
                value += UInt64(data.bytes.count)
                return value
            }
            box.withLock { $0 }?.receive(TerminalData(streamID: id, offset: sum, bytes: data.bytes))
        }, requestClose: { _ in })
        box.withLock { $0 = stream }
        state.withLock { $0.streams.append(stream) }
        return stream
    }
}
