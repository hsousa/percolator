import Foundation

/// The port tunnel's wire constants (#259, protocol 56). A port stream carries bytes between a client and a TCP socket on
/// the daemon host's loopback. Its bytes travel in data frames with the `TerminalData` header; its stream ID is allocated
/// by the daemon with the top bit set, so a data frame routes on that bit in both directions (terminal IDs never have it).
///
/// For a port stream `offset` is a credit counter, never a position: daemon to client it is the cumulative number of
/// upstream bytes the daemon has written to the socket; client to daemon it is the cumulative number of downstream bytes
/// the client has consumed. Each side stops sending when `sent - acked >= window`. A frame may have an empty payload
/// (a pure ack). Counters only grow; a smaller one is ignored. Daemon-to-client credit offsets may arrive out of order (the down pump captures `written` before awaiting its send, the up pump may send a later ack first): the client keeps the maximum.
///
/// Windows bound bytes (memory) per stream, not frames. The receiver's frame buffer (`FramedConnection.defaultFrameCapacity`,
/// overflow drops the whole connection) counts frames: the daemon paces each stream to ~1000 frames/s (1 ms after a down
/// frame under 16 KiB); per connection only that 1024-frame buffer bounds it (64 paced streams can still exceed it during a
/// long read stall; terminals share the exposure).
public enum PortWire {
    public static let streamFlag: UInt32 = 0x8000_0000
    /// Open port streams per connection; the next `port.open` fails with `portLimit`.
    public static let maxStreams = 64
    public static let maxChunk = TerminalData.maxChunk
    /// Bytes either side may have in flight (sent, not yet acked).
    public static let window = 1 << 20
    /// A receiver acks once this many bytes are unacked.
    public static let ackStep = window / 4

    public static func isPortStream(_ streamID: UInt32) -> Bool { streamID & streamFlag != 0 }
}

/// `port.open`: dial `127.0.0.1:<port>` on the daemon host (then `::1` after any failure of the first dial: refusal or
/// the dial timeout); answered `.portOpened`, or
/// `portRefused` when neither accepts, `portLimit` past `PortWire.maxStreams`, `invalidRequest` for port 0.
/// There is deliberately no host field: the daemon never dials anything but its own loopback.
public struct PortOpenParams: Codable, Hashable, Sendable {
    public var port: UInt16
    public init(port: UInt16) { self.port = port }
}

/// `port.open`'s answer. Data frames for `streamID` follow the answer.
public struct PortOpened: Codable, Hashable, Sendable {
    public var streamID: UInt32
    public init(streamID: UInt32) { self.streamID = streamID }
}

/// `port.close`: ends the stream and its socket; answered `.accepted` also for a stream already gone (the two ends race).
/// The daemon sends no `portClosed` notice for a close the client asked for.
public struct PortCloseParams: Codable, Hashable, Sendable {
    public var streamID: UInt32
    public init(streamID: UInt32) { self.streamID = streamID }
}

/// Why the daemon ended a stream on its own (`Envelope.portClosed`).
public enum PortCloseReason: String, Codable, Hashable, Sendable {
    /// The target closed in order; every byte it sent was already delivered.
    case eof
    /// A socket error, or the client breached the protocol.
    case error
    /// A flow-control bound was exceeded (the client sent more than a window past what the daemon had written); only
    /// this stream ends.
    case limit

    /// Tolerant: a reason from a newer peer decodes as `error`.
    public init(from decoder: any Decoder) throws {
        self = PortCloseReason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .error
    }
}

/// A stream the daemon ended on its own, pushed to the connection that owns it.
public struct PortClosed: Codable, Hashable, Sendable {
    public var streamID: UInt32
    public var reason: PortCloseReason
    public init(streamID: UInt32, reason: PortCloseReason) {
        self.streamID = streamID
        self.reason = reason
    }
}
