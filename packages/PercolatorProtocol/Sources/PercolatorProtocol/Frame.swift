import Foundation

public enum FrameKind: UInt8, Sendable, Equatable {
    /// JSON-encoded `Envelope`.
    case control = 0
    /// Raw bytes (terminal output, later video). Routing metadata is defined by the feature using it.
    case data = 1
    /// Attachment upload bytes, client to daemon only (`UploadChunk`). Added in 53 (#130).
    case upload = 2
}

public struct Frame: Sendable, Equatable {
    public var kind: FrameKind
    public var payload: Data

    public init(kind: FrameKind, payload: Data) {
        self.kind = kind
        self.payload = payload
    }
}

public enum FrameError: Error, Equatable, Sendable {
    case emptyFrame
    case frameTooLarge(Int)
    case unknownKind(UInt8)
    case unexpectedKind(FrameKind)
}

/// Wire layout: u32 big-endian length (tag byte + payload), 1 tag byte, payload.
public enum FrameCodec {
    public static let maxFrameLength = 16 * 1024 * 1024

    /// True when `frame` is within `maxFrameLength` (tag byte + payload).
    public static func fits(_ frame: Frame) -> Bool {
        1 + frame.payload.count <= maxFrameLength
    }

    public static func encode(_ frame: Frame) throws -> Data {
        let length = 1 + frame.payload.count
        guard length <= maxFrameLength else { throw FrameError.frameTooLarge(length) }
        var data = Data(capacity: 4 + length)
        withUnsafeBytes(of: UInt32(length).bigEndian) { data.append(contentsOf: $0) }
        data.append(frame.kind.rawValue)
        data.append(frame.payload)
        return data
    }
}

/// Incremental decoder: feed arbitrary chunks, get back every complete frame.
public struct FrameDecoder: Sendable {
    private var buffer: [UInt8] = []
    /// Index of the first unconsumed byte; consumed bytes are dropped in bulk, not per frame.
    private(set) var readIndex = 0
    private static let compactThreshold = 64 * 1024

    public init() {}

    /// Test-visible (internal): `bufferedByteCount`, `readIndex`, `bufferCount`, `bufferCapacity` pin compaction and shrink.
    var bufferedByteCount: Int { buffer.count - readIndex }
    var bufferCount: Int { buffer.count }
    var bufferCapacity: Int { buffer.capacity }

    public mutating func append(_ data: Data) throws -> [Frame] {
        buffer.append(contentsOf: data)
        var frames: [Frame] = []
        while buffer.count - readIndex >= 4 {
            let i = readIndex
            let length = Int(buffer[i]) << 24 | Int(buffer[i + 1]) << 16 | Int(buffer[i + 2]) << 8 | Int(buffer[i + 3])
            guard length >= 1 else { throw FrameError.emptyFrame }
            guard length <= FrameCodec.maxFrameLength else { throw FrameError.frameTooLarge(length) }
            guard buffer.count - i >= 4 + length else { break }
            guard let kind = FrameKind(rawValue: buffer[i + 4]) else { throw FrameError.unknownKind(buffer[i + 4]) }
            frames.append(Frame(kind: kind, payload: Data(buffer[(i + 5) ..< (i + 4 + length)])))
            readIndex += 4 + length
        }
        if readIndex == buffer.count {
            // A huge frame must not pin its capacity for the connection's life.
            if buffer.capacity > 1 << 20 { buffer = [] } else { buffer.removeAll(keepingCapacity: true) }
            readIndex = 0
        } else if readIndex >= Self.compactThreshold, readIndex * 2 >= buffer.count {
            buffer.removeFirst(readIndex)
            readIndex = 0
        }
        return frames
    }
}

extension Envelope {
    /// One encoder and one decoder for every frame (#647), not a fresh configured one per streamed delta. Both are
    /// `Sendable` and keep no state between calls.
    private static let frameEncoder = PercolatorJSON.encoder()
    static let frameDecoder = PercolatorJSON.decoder()

    public func frame() throws -> Frame {
        Frame(kind: .control, payload: try Self.frameEncoder.encode(self))
    }

    public init(frame: Frame) throws {
        guard frame.kind == .control else { throw FrameError.unexpectedKind(frame.kind) }
        self = try Self.frameDecoder.decode(Envelope.self, from: frame.payload)
    }
}

/// Just an envelope's discriminator and request id, readable even when the rest of the
/// message is something this build can't decode (unknown method, result kind or event).
public struct EnvelopeHeader: Sendable, Equatable, Decodable {
    public var type: String
    public var id: UInt64?

    public init?(frame: Frame) {
        guard frame.kind == .control,
              let header = try? Envelope.frameDecoder.decode(EnvelopeHeader.self, from: frame.payload) else { return nil }
        self = header
    }

    private enum CodingKeys: String, CodingKey { case type, id }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        id = try container.decodeIfPresent(UInt64.self, forKey: .id)
    }
}
