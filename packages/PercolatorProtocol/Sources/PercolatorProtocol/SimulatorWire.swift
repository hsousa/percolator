import Foundation

/// Simulator video lane constants (#289, v62).
public enum SimulatorWire {
    public static let streamFlag: UInt32 = 0x4000_0000
    public static let streamMask: UInt32 = 0xC000_0000
    public static func isVideoStream(_ id: UInt32) -> Bool { id & streamMask == streamFlag }
    public static let maxFramePayload = 4 * 1024 * 1024
    /// A whole browser still (PNG, all its chunks; #1521).
    public static let maxStillBytes = 8 * 1024 * 1024
}

/// Shared-memory frame ring layout (#289). Constants only; little-endian native.
public enum SimulatorRingLayout {
    /// "PCLR"
    public static let magic: UInt32 = 0x5043_4C52
    public static let version: UInt32 = 1
    public static let headerSize = 64
    public static let slotCount = 3
    public static let magicOffset = 0
    public static let versionOffset = 4
    public static let widthOffset = 8
    public static let heightOffset = 12
    public static let bytesPerRowOffset = 16
    public static let slotCountOffset = 20
    public static let latestOffset = 24
    public static let orientationOffset = 28
    public static let epochOffset = 32
    /// u64
    public static let frameCounterOffset = 40
    /// u32 x `slotCount` (48, 52, 56)
    public static let slotSeqOffset = 48
    public static func slotSize(bytesPerRow: Int, height: Int) -> Int { bytesPerRow * height }
    public static func slotOffset(_ index: Int, bytesPerRow: Int, height: Int) -> Int {
        headerSize + index * slotSize(bytesPerRow: bytesPerRow, height: height)
    }
    public static func totalSize(bytesPerRow: Int, height: Int) -> Int {
        headerSize + slotCount * slotSize(bytesPerRow: bytesPerRow, height: height)
    }
}

public enum SimulatorCodec: UInt8, Sendable {
    case hevc = 1
    case h264 = 2
    /// 259 (#1528): HEVC 4:4:4, remote browser pages only.
    case hevc444 = 3
}

public enum SimulatorLaneStopReason: UInt8, Sendable {
    case normal = 0
    case superseded = 1
    case unsupported = 2
    case stalled = 3
    case detached = 4
}

/// A source region, normalised 0...65535 per axis (#317/#332 generic lane fields; browser v1 sends none).
public struct LaneRegion: Equatable, Hashable, Sendable {
    public var x: UInt16
    public var y: UInt16
    public var w: UInt16
    public var h: UInt16
    public init(x: UInt16, y: UInt16, w: UInt16, h: UInt16) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// Optional `start` tail: a region request and/or a fixed output size (both sizes or neither). Encoded only when non-nil
/// and not empty: u8 bits (bit0 region, bit1 size) + region 4 x u16 + size 2 x u16.
public struct LaneStartOptions: Equatable, Hashable, Sendable {
    public var region: LaneRegion?
    public var outputWidth: UInt16?
    public var outputHeight: UInt16?
    public init(region: LaneRegion? = nil, outputWidth: UInt16? = nil, outputHeight: UInt16? = nil) {
        self.region = region
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
    }

    var isEmpty: Bool { region == nil && outputWidth == nil && outputHeight == nil }
}

/// One piece of a lossless picture (PNG) of a settled browser page (#1521): `content` = the content id of the frames
/// showing the same page. Pieces come in order, `index` 0..<`count`; `width` x `height` = the picture's pixels.
public struct LaneStillChunk: Equatable, Hashable, Sendable {
    public var epoch: UInt32
    public var content: UInt32
    public var index: UInt16
    public var count: UInt16
    public var width: UInt16
    public var height: UInt16
    public var bytes: Data
    public init(epoch: UInt32, content: UInt32, index: UInt16, count: UInt16, width: UInt16, height: UInt16, bytes: Data) {
        self.epoch = epoch
        self.content = content
        self.index = index
        self.count = count
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

/// One message on a simulator video stream (#289): a `FrameKind.data` frame whose `TerminalData` header (offset 0) is
/// followed by a tag byte and a big-endian body. Decoding is bounds-checked and never traps. Encoding traps
/// (`precondition`) on more than 255 `codecPrefs` or `parameterSets`, or a parameter set over 65535 bytes: dropping
/// one would still decode but yield a broken stream, so fail loudly.
public enum SimulatorLaneMessage: Equatable, Sendable {
    case start(version: UInt8, epoch: UInt32, maxLongSide: UInt16, codecPrefs: [SimulatorCodec], options: LaneStartOptions? = nil)
    case config(codec: SimulatorCodec, pixelWidth: UInt16, pixelHeight: UInt16, displayScale: Float,
                orientationDegrees: UInt16, epoch: UInt32, parameterSets: [Data])
    case frame(seq: UInt32, keyframe: Bool, ptsUs: UInt64, payload: Data, refresh: Bool = false, region: LaneRegion? = nil,
               /// Changes when the page's pixels do (#1521); only on a stream attached with `stills`.
               content: UInt32? = nil)
    /// `epoch` = the stream's `start` epoch: an ack of an older stream never credits a newer one.
    case ack(epoch: UInt32, seq: UInt32, receiptUs: UInt64)
    case keyframeRequest
    case stop(SimulatorLaneStopReason)
    case still(LaneStillChunk)
    case stillAck(epoch: UInt32, content: UInt32, index: UInt16)

    public static let laneVersion: UInt8 = 1

    private enum Tag: UInt8 {
        case start = 1, config, frame, ack, keyframeRequest, stop, still, stillAck
    }

    public func frame(streamID: UInt32) -> Frame {
        var body = Data()
        switch self {
        case let .start(version, epoch, maxLongSide, codecPrefs, options):
            body.append(Tag.start.rawValue)
            body.append(version)
            body.appendBE(epoch)
            body.appendBE(maxLongSide)
            precondition(codecPrefs.count <= 255, "lane start: more than 255 codec prefs")
            body.append(UInt8(codecPrefs.count))
            for codec in codecPrefs { body.append(codec.rawValue) }
            if let options, !options.isEmpty {
                precondition((options.outputWidth == nil) == (options.outputHeight == nil),
                             "lane start: output width and height go together")
                body.append((options.region != nil ? 1 : 0) | (options.outputWidth != nil ? 2 : 0))
                if let region = options.region { body.appendRegion(region) }
                if let width = options.outputWidth, let height = options.outputHeight {
                    body.appendBE(width)
                    body.appendBE(height)
                }
            }
        case let .config(codec, width, height, scale, orientation, epoch, sets):
            body.append(Tag.config.rawValue)
            body.append(codec.rawValue)
            body.appendBE(width)
            body.appendBE(height)
            body.appendBE(scale.bitPattern)
            body.appendBE(orientation)
            body.appendBE(epoch)
            precondition(sets.count <= 255, "lane config: more than 255 parameter sets")
            body.append(UInt8(sets.count))
            for set in sets {
                precondition(set.count <= Int(UInt16.max), "lane config: parameter set longer than 65535 bytes")
                body.appendBE(UInt16(set.count))
                body.append(set)
            }
        case let .frame(seq, keyframe, ptsUs, payload, refresh, region, content):
            body.append(Tag.frame.rawValue)
            body.appendBE(seq)
            body.append((keyframe ? 1 : 0) | (refresh ? 2 : 0) | (region != nil ? 8 : 0) | (content != nil ? 16 : 0))
            body.appendBE(ptsUs)
            if let region { body.appendRegion(region) }
            if let content { body.appendBE(content) }
            body.append(payload)
        case let .ack(epoch, seq, receiptUs):
            body.append(Tag.ack.rawValue)
            body.appendBE(epoch)
            body.appendBE(seq)
            body.appendBE(receiptUs)
        case .keyframeRequest:
            body.append(Tag.keyframeRequest.rawValue)
        case let .stop(reason):
            body.append(Tag.stop.rawValue)
            body.append(reason.rawValue)
        case let .still(chunk):
            body.append(Tag.still.rawValue)
            body.appendBE(chunk.epoch)
            body.appendBE(chunk.content)
            body.appendBE(chunk.index)
            body.appendBE(chunk.count)
            body.appendBE(chunk.width)
            body.appendBE(chunk.height)
            body.append(chunk.bytes)
        case let .stillAck(epoch, content, index):
            body.append(Tag.stillAck.rawValue)
            body.appendBE(epoch)
            body.appendBE(content)
            body.appendBE(index)
        }
        return TerminalData(streamID: streamID, offset: 0, bytes: body).frame()
    }

    /// nil for a non-data frame, a non-video stream, an unknown tag or a short/garbled body.
    public init?(frame: Frame, streamID: inout UInt32) {
        guard let data = TerminalData(frame: frame), let message = SimulatorLaneMessage(data: data) else { return nil }
        streamID = data.streamID
        self = message
    }

    /// nil unless `data` is on a video stream and carries a well-formed lane message.
    public init?(data: TerminalData) {
        guard SimulatorWire.isVideoStream(data.streamID) else { return nil }
        var reader = LaneByteReader(data.bytes)
        guard let rawTag = reader.u8(), let tag = Tag(rawValue: rawTag) else { return nil }
        switch tag {
        case .start:
            guard let version = reader.u8(), let epoch = reader.u32(), let side = reader.u16(),
                  let count = reader.u8(), let raw = reader.bytes(Int(count)) else { return nil }
            var options: LaneStartOptions?
            if !reader.isAtEnd {
                guard let bits = reader.u8(), bits & ~0x03 == 0 else { return nil }
                var parsed = LaneStartOptions()
                if bits & 1 != 0 {
                    guard let region = reader.region() else { return nil }
                    parsed.region = region
                }
                if bits & 2 != 0 {
                    guard let width = reader.u16(), let height = reader.u16() else { return nil }
                    parsed.outputWidth = width
                    parsed.outputHeight = height
                }
                guard reader.isAtEnd else { return nil }
                options = parsed.isEmpty ? nil : parsed
            }
            self = .start(version: version, epoch: epoch, maxLongSide: side,
                          codecPrefs: raw.compactMap { SimulatorCodec(rawValue: $0) }, options: options)
        case .config:
            guard let codecRaw = reader.u8(), let codec = SimulatorCodec(rawValue: codecRaw),
                  let width = reader.u16(), let height = reader.u16(), let scale = reader.u32(),
                  let orientation = reader.u16(), let epoch = reader.u32(), let count = reader.u8() else { return nil }
            var sets: [Data] = []
            for _ in 0..<Int(count) {
                guard let length = reader.u16(), let set = reader.bytes(Int(length)) else { return nil }
                sets.append(Data(set))
            }
            guard reader.isAtEnd else { return nil }
            self = .config(codec: codec, pixelWidth: width, pixelHeight: height, displayScale: Float(bitPattern: scale),
                           orientationDegrees: orientation, epoch: epoch, parameterSets: sets)
        case .frame:
            guard let frame = Self.frame(from: &reader) else { return nil }
            self = frame
        case .ack:
            guard let epoch = reader.u32(), let seq = reader.u32(), let receipt = reader.u64(), reader.isAtEnd else { return nil }
            self = .ack(epoch: epoch, seq: seq, receiptUs: receipt)
        case .keyframeRequest:
            guard reader.isAtEnd else { return nil }
            self = .keyframeRequest
        case .stop:
            guard let raw = reader.u8(), reader.isAtEnd else { return nil }
            self = .stop(SimulatorLaneStopReason(rawValue: raw) ?? .normal)
        case .still:
            guard let epoch = reader.u32(), let content = reader.u32(), let index = reader.u16(), let count = reader.u16(),
                  let width = reader.u16(), let height = reader.u16(), index < count, width > 0, height > 0, !reader.isAtEnd
            else { return nil }
            self = .still(LaneStillChunk(epoch: epoch, content: content, index: index, count: count, width: width, height: height,
                                         bytes: Data(reader.rest())))
        case .stillAck:
            guard let epoch = reader.u32(), let content = reader.u32(), let index = reader.u16(), reader.isAtEnd else { return nil }
            self = .stillAck(epoch: epoch, content: content, index: index)
        }
    }

    private static func frame(from reader: inout LaneByteReader) -> Self? {
        guard let seq = reader.u32(), let flags = reader.u8(), let pts = reader.u64() else { return nil }
        var region: LaneRegion?
        if flags & 8 != 0 {
            guard let parsed = reader.region() else { return nil }
            region = parsed
        }
        var content: UInt32?
        if flags & 16 != 0 {
            guard let parsed = reader.u32() else { return nil }
            content = parsed
        }
        return .frame(seq: seq, keyframe: flags & 1 != 0, ptsUs: pts, payload: Data(reader.rest()),
                      refresh: flags & 2 != 0, region: region, content: content)
    }
}

/// Bounds-checked big-endian reader: every read returns nil past the end.
private struct LaneByteReader {
    private let data: Data
    private var position: Int

    init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    var isAtEnd: Bool { position == data.endIndex }

    mutating func bytes(_ count: Int) -> Data? {
        guard count >= 0, data.endIndex - position >= count else { return nil }
        defer { position += count }
        return data[position..<(position + count)]
    }

    mutating func rest() -> Data {
        defer { position = data.endIndex }
        return data[position...]
    }

    mutating func u8() -> UInt8? { bytes(1)?.first }

    mutating func u16() -> UInt16? { bytes(2)?.reduce(0) { $0 << 8 | UInt16($1) } }

    mutating func u32() -> UInt32? { bytes(4)?.reduce(0) { $0 << 8 | UInt32($1) } }

    mutating func u64() -> UInt64? { bytes(8)?.reduce(0) { $0 << 8 | UInt64($1) } }

    mutating func region() -> LaneRegion? {
        guard let x = u16(), let y = u16(), let w = u16(), let h = u16() else { return nil }
        return LaneRegion(x: x, y: y, w: w, h: h)
    }
}

private extension Data {
    mutating func appendRegion(_ region: LaneRegion) {
        appendBE(region.x)
        appendBE(region.y)
        appendBE(region.w)
        appendBE(region.h)
    }

    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
