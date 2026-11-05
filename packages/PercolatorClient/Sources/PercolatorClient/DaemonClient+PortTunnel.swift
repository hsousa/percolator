import Foundation
import PercolatorProtocol

/// What the browser forwards need from a daemon connection. `DaemonClient` is the real one; tests and the Mac hosted
/// tests supply their own (an in-process opener over real loopback sockets, an echo).
public protocol PortTunnelOpening: Sendable {
    /// A new stream to `port` on the daemon host's loopback; throws the daemon's `ProtocolError` (`portRefused`,
    /// `portLimit`, `invalidRequest`) or `ClientError.connectionClosed`.
    func openPort(_ port: UInt16) async throws -> PortStream
}

/// The client's port-stream routing state (`DaemonClient.portTunnels`).
struct PortTunnelRouting {
    /// Bytes held for ids no stream owns yet; past it the id is marked overflowed and its stream ends `limit` when claimed.
    static let heldByteCapacity = 16 * 1024 * 1024

    var streams: [UInt32: PortStream] = [:]
    var opensInFlight = 0
    var held: [UInt32: [TerminalData]] = [:]
    var heldClosed: [UInt32: PortCloseReason] = [:]
    var heldBytes = 0
    var overflowed: Set<UInt32> = []

    mutating func hold(_ data: TerminalData) {
        guard !overflowed.contains(data.streamID) else { return }
        if heldBytes + data.bytes.count > Self.heldByteCapacity {
            overflowed.insert(data.streamID)
            _ = takeHeld(data.streamID)
            return
        }
        held[data.streamID, default: []].append(data)
        heldBytes += data.bytes.count
    }

    mutating func takeHeld(_ id: UInt32) -> [TerminalData] {
        let list = held.removeValue(forKey: id) ?? []
        heldBytes -= list.reduce(0) { $0 + $1.bytes.count }
        return list
    }

    mutating func dropHeld() {
        held.removeAll()
        heldClosed.removeAll()
        overflowed.removeAll()
        heldBytes = 0
    }
}

extension DaemonClient: PortTunnelOpening {
    /// `port.open`: the daemon dials its own `127.0.0.1`/`::1` at `port` and answers a stream. Frames that reach the client
    /// before the answer is processed are held and released to the stream on claim. A caller cancelled while the open is in
    /// flight still waits for the answer, then closes the stream it names and throws `CancellationError` (the daemon's
    /// stream slot is never leaked).
    public func openPort(_ port: UInt16) async throws -> PortStream {
        if isClosed { throw ClientError.connectionClosed }
        portTunnels.opensInFlight += 1
        defer {
            portTunnels.opensInFlight -= 1
            if portTunnels.opensInFlight == 0 { portTunnels.dropHeld() }
        }
        // Unstructured so the caller's cancellation can't drop an answer that names an open stream.
        let response = try await Task { try await self.request(.portOpen(PortOpenParams(port: port))) }.value
        switch response {
        case .portOpened(let opened):
            let stream = claimPort(opened.streamID)
            if Task.isCancelled {
                await stream.close()
                throw CancellationError()
            }
            return stream
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    private func claimPort(_ id: UInt32) -> PortStream {
        let stream = PortStream(
            streamID: id,
            sendFrame: { [weak self] frame in
                guard let self else { throw ClientError.connectionClosed }
                try await self.sendRaw(frame)
            },
            requestClose: { [weak self] id in await self?.closePort(id) }
        )
        // The connection may have gone between the answer and this claim: `finishPortTunnels` already ran.
        if isClosed {
            stream.end(.connectionLost)
            return stream
        }
        portTunnels.streams[id] = stream
        var breached = portTunnels.overflowed.remove(id) != nil
        for data in portTunnels.takeHeld(id) where !breached { breached = !stream.receive(data) }
        if breached {
            stream.end(.limit)
            portTunnels.streams[id] = nil
            portTunnels.heldClosed[id] = nil
            Task { await self.closePort(id) }
        } else if let reason = portTunnels.heldClosed.removeValue(forKey: id) {
            stream.end(PortEnd(reason))
            portTunnels.streams[id] = nil
        }
        return stream
    }

    /// Forgets the stream and tells the daemon (best effort: the connection may be gone). Sent from an unstructured task:
    /// a closer whose own task is cancelled (a torn-down forward) must still free the daemon's stream.
    func closePort(_ id: UInt32) async {
        portTunnels.streams[id] = nil
        _ = try? await Task { try await self.request(.portClose(PortCloseParams(streamID: id))) }.value
    }

    /// A data frame with the port bit: to its stream, held while an open is in flight, else dropped (late frames of a
    /// closed stream).
    func deliverPortTunnel(_ data: TerminalData) {
        if let stream = portTunnels.streams[data.streamID] {
            if !stream.receive(data) {
                // The daemon breached the window: the stream ended `limit`; close the daemon's side.
                portTunnels.streams[data.streamID] = nil
                Task { await self.closePort(data.streamID) }
            }
            return
        }
        guard portTunnels.opensInFlight > 0 else { return }
        portTunnels.hold(data)
    }

    func receivePortClosed(_ closed: PortClosed) {
        if let stream = portTunnels.streams.removeValue(forKey: closed.streamID) {
            stream.end(PortEnd(closed.reason))
        } else if portTunnels.opensInFlight > 0 {
            portTunnels.heldClosed[closed.streamID] = closed.reason
        }
    }

    /// Connection teardown: every port stream ends `connectionLost` (readers drain what arrived, parked writers throw).
    func finishPortTunnels() {
        let streams = portTunnels.streams.values
        portTunnels.streams.removeAll()
        portTunnels.dropHeld()
        for stream in streams { stream.end(.connectionLost) }
    }

    /// The terminal stream id after `id`: counts up from 1 to `0x3FFF_FFFF`, then wraps to 1. Never 0, never in the
    /// video range (`01…`) or the port range (top bit).
    static func nextTerminalStreamID(after id: UInt32) -> UInt32 {
        let next = id &+ 1
        return next == 0 || SimulatorWire.isVideoStream(next) || PortWire.isPortStream(next) ? 1 : next
    }
}
