import Foundation
import PercolatorProtocol

/// One host media record (#317, host `media_channel.h`).
struct HostMediaRecord: Equatable, Sendable {
    static let keyframe: UInt8 = 1, refresh: UInt8 = 2, hevc: UInt8 = 4, crop: UInt8 = 8, content: UInt8 = 0x10, still: UInt8 = 0x20, ended: UInt8 = 0x80
    var sid: String
    var flags: UInt8
    var ptsUs: UInt64
    var width: UInt16
    var height: UInt16
    /// LTR token + 1 (0 = none).
    var ltr: UInt64
    /// Present only with the `crop` flag (decode); encode writes it (zeros when nil) only with that flag.
    var crop: LaneRegion?
    /// Changes when the page's pixels do (#1521); present only with the `content` flag (encodes with `stills`).
    var content: UInt32?
    /// AVCC (4-byte lengths); for an `ended` record the reason text, for a `still` a PNG (no video).
    var payload: Data
    var isKeyframe: Bool { flags & Self.keyframe != 0 }
    var isRefresh: Bool { flags & Self.refresh != 0 }
    var isStill: Bool { flags & Self.still != 0 }
    var isHEVC: Bool { flags & Self.hevc != 0 }
    var isEnded: Bool { flags & Self.ended != 0 }
}

/// Daemon → host control line on the media connection (host `ParseMediaControl`: exact args, decimal text).
enum HostMediaControl: Equatable, Sendable {
    case encode(tab: String, sid: String, bitrate: Int, fps: Int, maxPixels: Int, stills: Bool = false, fullColour: Bool = false)
    case rate(sid: String, bitrate: Int, fps: Int)
    case keyframe(sid: String), refresh(sid: String), stop(sid: String)
    /// Token + 1 values as the records carry them.
    case ltr(sid: String, tokens: [UInt64])
    case hold(sid: String, on: Bool)

    /// Host `ParseMediaControl` bounds (`args.h` / `media_channel.h`: `kMinCastBitrate…kMaxCastBitrate`, fps 1…`kMaxMediaFps`,
    /// `kMinMediaPixels…kMaxCastArea`).
    static let bitrateRange = 100_000 ... 100_000_000
    static let fpsRange = 1 ... 60
    static let maxPixelsRange = 4096 ... 4096 * 2304

    /// Everything the host would refuse silently (it never answers a control): sid `[A-Za-z0-9_-]{1,32}`, non-empty tab,
    /// bitrate/fps/maxPixels inside the host's ranges, 1…64 tokens each ≥ 1. Keep in sync with the host.
    var isValid: Bool {
        guard HostMediaCodec.isValidSid(sid) else { return false }
        switch self {
        case let .encode(tab, _, bitrate, fps, maxPixels, _, _): return !tab.isEmpty && Self.bitrateRange.contains(bitrate) && Self.fpsRange.contains(fps)
                && Self.maxPixelsRange.contains(maxPixels)
        case let .rate(_, bitrate, fps): return Self.bitrateRange.contains(bitrate) && Self.fpsRange.contains(fps)
        case let .ltr(_, tokens): return (1 ... HostMediaCodec.maxLtrTokens).contains(tokens.count) && !tokens.contains(0)
        case .keyframe, .refresh, .stop, .hold: return true
        }
    }

    var sid: String {
        switch self {
        case let .encode(_, sid, _, _, _, _, _), let .rate(sid, _, _), let .keyframe(sid), let .refresh(sid), let .stop(sid),
             let .ltr(sid, _), let .hold(sid, _):
            sid
        }
    }

    var op: String {
        switch self {
        case .encode: "encode"
        case .rate: "rate"
        case .keyframe: "keyframe"
        case .refresh: "refresh"
        case .stop: "stop"
        case .ltr: "ltr"
        case .hold: "hold"
        }
    }

    var args: [String: String] {
        switch self {
        case let .encode(tab, sid, bitrate, fps, maxPixels, stills, fullColour):
            ["tab": tab, "sid": sid, "bitrate": String(bitrate), "fps": String(fps), "maxPixels": String(maxPixels)]
                .merging(stills ? ["stills": "true"] : [:]) { $1 }
                .merging(fullColour ? ["codec": "hevc444"] : [:]) { $1 }
        case let .rate(sid, bitrate, fps): ["sid": sid, "bitrate": String(bitrate), "fps": String(fps)]
        case let .keyframe(sid), let .refresh(sid), let .stop(sid): ["sid": sid]
        case let .ltr(sid, tokens): ["sid": sid, "tokens": tokens.map(String.init).joined(separator: ",")]
        case let .hold(sid, on): ["sid": sid, "on": on ? "true" : "false"]
        }
    }
}

/// The media connection's wire (#317): host → daemon binary records
/// `u32 len (bytes after len) | u8 sidLen | sid | u8 flags | u64 ptsUs | u16 w | u16 h | u64 ltr | [4 x u16 crop] | [u32 content] | payload`
/// (big-endian, = host `EncodeMediaRecord`/`DecodeMediaRecord`), daemon → host NDJSON control lines.
enum HostMediaCodec {
    static let maxPayload = SimulatorWire.maxFramePayload
    /// A `still` record's (host `kMaxStillPayload`).
    static let maxStillPayload = SimulatorWire.maxStillBytes
    static let maxSidLength = 32
    static let maxLtrTokens = 64
    static let maxRecord = 4 + 1 + 32 + 1 + 8 + 2 + 2 + 8 + 8 + 4 + maxStillPayload
    enum Failure: Error, Equatable { case oversize, malformed }

    /// = host `IsValidSid`: `^[A-Za-z0-9_-]{1,32}$`.
    static func isValidSid(_ sid: String) -> Bool {
        let bytes = sid.utf8
        guard (1 ... maxSidLength).contains(bytes.count) else { return false }
        return bytes.allSatisfy(isSidByte)
    }

    private static func isSidByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "0") ... UInt8(ascii: "9"),
             UInt8(ascii: "_"), UInt8(ascii: "-"):
            true
        default: false
        }
    }

    /// Splits complete records off the front of `buffer` (partial tail kept). Throws on a length over `maxRecord` or a
    /// record that doesn't decode: the caller drops the connection (records before it in `buffer` are lost: a reader
    /// that must deliver them uses `next`).
    static func take(_ buffer: inout Data) throws(Failure) -> [HostMediaRecord] {
        var records: [HostMediaRecord] = []
        while let record = try next(&buffer) { records.append(record) }
        return records
    }

    /// The first complete record, removed from `buffer`; nil = not complete yet (`buffer` unchanged). Throws `.oversize`
    /// as soon as the 4 length bytes say more than `maxRecord - 4`, `.malformed` for a whole record that doesn't decode.
    static func next(_ buffer: inout Data) throws(Failure) -> HostMediaRecord? {
        let start = buffer.startIndex
        guard buffer.endIndex - start >= 4 else { return nil }
        let length = Int(readBE(buffer, at: start, bytes: 4))
        guard length <= maxRecord - 4 else { throw .oversize }
        let body = start + 4 ..< start + 4 + length
        guard buffer.endIndex >= body.upperBound else { return nil }
        guard let record = decodeBody(buffer, body) else { throw .malformed }
        // Slicing keeps the storage (no copy per record); the reader re-bases the partial tail when it appends.
        buffer = buffer[body.upperBound...]
        return record
    }

    /// One record body (after its length) in `data[range]`, or nil on any bound violation.
    private static func decodeBody(_ data: Data, _ range: Range<Data.Index>) -> HostMediaRecord? {
        var position = range.lowerBound
        func next(_ bytes: Int) -> UInt64? {
            guard range.upperBound - position >= bytes else { return nil }
            defer { position += bytes }
            return readBE(data, at: position, bytes: bytes)
        }
        guard let sidLength = next(1).map(Int.init), (1 ... maxSidLength).contains(sidLength),
              range.upperBound - position >= sidLength else { return nil }
        let sidBytes = data[position ..< position + sidLength]
        guard sidBytes.allSatisfy(isSidByte) else { return nil }
        position += sidLength
        guard let flags = next(1).map(UInt8.init), let pts = next(8), let width = next(2), let height = next(2),
              let ltr = next(8) else { return nil }
        var crop: LaneRegion?
        if flags & HostMediaRecord.crop != 0 {
            guard let x = next(2), let y = next(2), let w = next(2), let h = next(2) else { return nil }
            crop = LaneRegion(x: UInt16(x), y: UInt16(y), w: UInt16(w), h: UInt16(h))
        }
        var content: UInt32?
        if flags & HostMediaRecord.content != 0 {
            guard let value = next(4) else { return nil }
            content = UInt32(value)
        }
        let limit = flags & HostMediaRecord.still != 0 ? maxStillPayload : maxPayload
        guard range.upperBound - position <= limit else { return nil }
        return HostMediaRecord(sid: String(decoding: sidBytes, as: UTF8.self), flags: flags, ptsUs: pts, width: UInt16(width),
                               height: UInt16(height), ltr: ltr, crop: crop, content: content,
                               payload: Data(data[position ..< range.upperBound]))
    }

    private static func readBE(_ data: Data, at index: Data.Index, bytes: Int) -> UInt64 {
        var value: UInt64 = 0
        for offset in 0 ..< bytes { value = value << 8 | UInt64(data[index + offset]) }
        return value
    }

    private static func appendBE(_ value: UInt64, bytes: Int, to data: inout Data) {
        for shift in stride(from: (bytes - 1) * 8, through: 0, by: -8) { data.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) }
    }

    /// Tests and the fake host. The caller keeps `sid` valid and `payload` ≤ `maxPayload` (not checked here).
    static func encode(_ record: HostMediaRecord) -> Data {
        let sid = Data(record.sid.utf8)
        let hasCrop = record.flags & HostMediaRecord.crop != 0
        let hasContent = record.flags & HostMediaRecord.content != 0
        let length = 1 + sid.count + 1 + 8 + 2 + 2 + 8 + (hasCrop ? 8 : 0) + (hasContent ? 4 : 0) + record.payload.count
        var data = Data(capacity: 4 + length)
        appendBE(UInt64(length), bytes: 4, to: &data)
        data.append(UInt8(truncatingIfNeeded: sid.count))
        data.append(sid)
        data.append(record.flags)
        appendBE(record.ptsUs, bytes: 8, to: &data)
        appendBE(UInt64(record.width), bytes: 2, to: &data)
        appendBE(UInt64(record.height), bytes: 2, to: &data)
        appendBE(record.ltr, bytes: 8, to: &data)
        if hasCrop {
            let crop = record.crop ?? LaneRegion(x: 0, y: 0, w: 0, h: 0)
            for value in [crop.x, crop.y, crop.w, crop.h] { appendBE(UInt64(value), bytes: 2, to: &data) }
        }
        if hasContent { appendBE(UInt64(record.content ?? 0), bytes: 4, to: &data) }
        data.append(record.payload)
        return data
    }

    /// One NDJSON line incl. "\n": `{"args":{…},"id":N,"op":…}` (sorted keys, every string JSON-escaped, so hostile text
    /// never breaks the line).
    static func control(_ control: HostMediaControl, id: Int) -> Data {
        var request = BrowserHostRequest(op: control.op, args: control.args)
        request.id = id
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Strings, an Int and a string map: encoding cannot fail.
        var line = (try? encoder.encode(request)) ?? Data()
        line.append(0x0A)
        return line
    }

    /// SPS (7) and PPS (8) NAL units of an AVCC keyframe (4-byte lengths; `hevc`: VPS 32, SPS 33, PPS 34), and the payload without them; nil = malformed
    /// (a zero length, a length past the end, a cut length field).
    static func splitParameterSets(_ avcc: Data, hevc: Bool = false) -> (sets: [Data], rest: Data)? {
        var sets: [Data] = []
        var rest = Data()
        var position = avcc.startIndex
        while position < avcc.endIndex {
            guard avcc.endIndex - position >= 4 else { return nil }
            let length = Int(readBE(avcc, at: position, bytes: 4))
            let unit = position + 4
            guard length > 0, avcc.endIndex - unit >= length else { return nil }
            let isSet = hevc ? (32 ... 34).contains(avcc[unit] >> 1 & 0x3F) : (7 ... 8).contains(avcc[unit] & 0x1F)
            if isSet {
                sets.append(Data(avcc[unit ..< unit + length]))
            } else {
                rest.append(avcc[position ..< unit + length])
            }
            position = unit + length
        }
        return (sets, rest)
    }
}
