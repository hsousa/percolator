import Foundation

public enum FrameKind: UInt8, Sendable, Equatable {
    /// JSON-encoded `Envelope`.
    case control = 0
    /// Raw bytes (terminal output, later video). Routing metadata is defined by the feature using it.
    case data = 1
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

    public static func encode(_ frame: Frame) -> Data {
        let length = UInt32(1 + frame.payload.count)
        var data = Data(capacity: 4 + Int(length))
        withUnsafeBytes(of: length.bigEndian) { data.append(contentsOf: $0) }
        data.append(frame.kind.rawValue)
        data.append(frame.payload)
        return data
    }
}

/// Incremental decoder: feed arbitrary chunks, get back every complete frame.
public struct FrameDecoder: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ data: Data) throws -> [Frame] {
        buffer.append(contentsOf: data)
        var frames: [Frame] = []
        while buffer.count >= 4 {
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            guard length >= 1 else { throw FrameError.emptyFrame }
            guard length <= FrameCodec.maxFrameLength else { throw FrameError.frameTooLarge(length) }
            guard buffer.count >= 4 + length else { break }
            guard let kind = FrameKind(rawValue: buffer[4]) else { throw FrameError.unknownKind(buffer[4]) }
            frames.append(Frame(kind: kind, payload: Data(buffer[5 ..< 4 + length])))
            buffer.removeFirst(4 + length)
        }
        return frames
    }
}

extension Envelope {
    public func frame() throws -> Frame {
        Frame(kind: .control, payload: try PercolatorJSON.encoder().encode(self))
    }

    public init(frame: Frame) throws {
        guard frame.kind == .control else { throw FrameError.unexpectedKind(frame.kind) }
        self = try PercolatorJSON.decoder().decode(Envelope.self, from: frame.payload)
    }
}
