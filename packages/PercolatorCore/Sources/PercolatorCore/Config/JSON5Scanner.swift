import Foundation

/// Byte-range map of a JSON5 document's objects, for `ConfigFileEditor`'s targeted edits. Expects input that already
/// parsed (`JSONSerialization` `.json5Allowed`); scalars are skipped, not validated. Offsets index the UTF-8 bytes.
struct JSON5Scanner {
    struct Object {
        /// Offsets of `{` and `}`.
        var open: Int
        var close: Int
        var members: [Member]
    }

    struct Member {
        var key: String
        var keyStart: Int
        var valueStart: Int
        var valueEnd: Int
        /// Offset of the `,` after the value, if any.
        var comma: Int?
        /// Set when the value is an object.
        var object: Object?

        /// End of the member including its comma.
        var end: Int { comma.map { $0 + 1 } ?? valueEnd }
    }

    struct Malformed: Error {}

    let bytes: [UInt8]
    private var index = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    /// Scans the top-level value, which must be an object.
    static func root(of bytes: [UInt8]) throws(Malformed) -> Object {
        var scanner = JSON5Scanner(bytes: bytes)
        scanner.skipTrivia()
        guard scanner.peek == UInt8(ascii: "{") else { throw Malformed() }
        return try scanner.object()
    }

    var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

    // MARK: trivia

    /// Skips whitespace (incl. NBSP, BOM, U+2028/2029) and comments.
    mutating func skipTrivia() {
        while let byte = peek {
            switch byte {
            case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20: index += 1
            case 0xC2 where byteAt(index + 1) == 0xA0: index += 2
            case 0xEF where byteAt(index + 1) == 0xBB && byteAt(index + 2) == 0xBF: index += 3
            case 0xE2 where byteAt(index + 1) == 0x80 && [0xA8, 0xA9].contains(byteAt(index + 2)): index += 3
            case UInt8(ascii: "/") where byteAt(index + 1) == UInt8(ascii: "/"):
                while let next = peek, next != 0x0A, next != 0x0D { index += 1 }
            case UInt8(ascii: "/") where byteAt(index + 1) == UInt8(ascii: "*"):
                index += 2
                while index < bytes.count, !(bytes[index] == UInt8(ascii: "*") && byteAt(index + 1) == UInt8(ascii: "/")) { index += 1 }
                index = min(index + 2, bytes.count)
            default: return
            }
        }
    }

    private func byteAt(_ offset: Int) -> UInt8? { offset < bytes.count ? bytes[offset] : nil }

    // MARK: values

    private mutating func object() throws(Malformed) -> Object {
        let open = index
        index += 1
        var members: [Member] = []
        while true {
            skipTrivia()
            guard let byte = peek else { throw Malformed() }
            if byte == UInt8(ascii: "}") { break }
            let keyStart = index
            let key = try self.key()
            skipTrivia()
            guard peek == UInt8(ascii: ":") else { throw Malformed() }
            index += 1
            skipTrivia()
            let valueStart = index
            let object = try value()
            var member = Member(key: key, keyStart: keyStart, valueStart: valueStart, valueEnd: index, comma: nil, object: object)
            skipTrivia()
            if peek == UInt8(ascii: ",") {
                member.comma = index
                index += 1
            } else if peek != UInt8(ascii: "}") {
                throw Malformed()
            }
            members.append(member)
        }
        let close = index
        index += 1
        return Object(open: open, close: close, members: members)
    }

    /// Skips one value; returns its map when it's an object.
    private mutating func value() throws(Malformed) -> Object? {
        guard let byte = peek else { throw Malformed() }
        switch byte {
        case UInt8(ascii: "{"):
            return try object()
        case UInt8(ascii: "["):
            index += 1
            while true {
                skipTrivia()
                guard let next = peek else { throw Malformed() }
                if next == UInt8(ascii: "]") { break }
                if next == UInt8(ascii: ",") { index += 1; continue }
                _ = try value()
            }
            index += 1
        case UInt8(ascii: "\""), UInt8(ascii: "'"):
            _ = try string()
        default:
            let start = index
            while let next = peek, !Self.isDelimiter(next) { index += 1 }
            if index == start { throw Malformed() }
        }
        return nil
    }

    private static func isDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"),
             UInt8(ascii: ":"), UInt8(ascii: "/"), 0xC2, 0xE2, 0xEF:
            true
        default: false
        }
    }

    private mutating func key() throws(Malformed) -> String {
        guard let byte = peek else { throw Malformed() }
        if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") { return try string() }
        let start = index
        while let next = peek, !Self.isDelimiter(next) { index += 1 }
        guard index > start else { throw Malformed() }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    /// Scans a quoted string and returns its decoded contents.
    private mutating func string() throws(Malformed) -> String {
        let quote = bytes[index]
        index += 1
        var decoded: [UInt8] = []
        while let byte = peek {
            index += 1
            if byte == quote { return String(decoding: decoded, as: UTF8.self) }
            if byte == UInt8(ascii: "\\") {
                try escape(into: &decoded)
            } else {
                decoded.append(byte)
            }
        }
        throw Malformed()
    }

    private mutating func escape(into decoded: inout [UInt8]) throws(Malformed) {
        guard let byte = peek else { throw Malformed() }
        index += 1
        let simple: [UInt8: UInt8] = [
            UInt8(ascii: "b"): 0x08, UInt8(ascii: "f"): 0x0C, UInt8(ascii: "n"): 0x0A, UInt8(ascii: "r"): 0x0D,
            UInt8(ascii: "t"): 0x09, UInt8(ascii: "v"): 0x0B, UInt8(ascii: "0"): 0x00,
        ]
        switch byte {
        case 0x0A: break // line continuation
        case 0x0D: if peek == 0x0A { index += 1 }
        case UInt8(ascii: "x"): append(scalar: try hex(2), to: &decoded)
        case UInt8(ascii: "u"):
            var scalar = try hex(4)
            if (0xD800..<0xDC00).contains(scalar), peek == UInt8(ascii: "\\"), byteAt(index + 1) == UInt8(ascii: "u") {
                index += 2
                let low = try hex(4)
                scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
            }
            append(scalar: scalar, to: &decoded)
        default: decoded.append(simple[byte] ?? byte)
        }
    }

    private mutating func hex(_ count: Int) throws(Malformed) -> UInt32 {
        guard index + count <= bytes.count,
              let value = UInt32(String(decoding: bytes[index..<index + count], as: UTF8.self), radix: 16)
        else { throw Malformed() }
        index += count
        return value
    }

    private func append(scalar: UInt32, to decoded: inout [UInt8]) {
        let character = Unicode.Scalar(scalar).map(Character.init) ?? "\u{FFFD}"
        decoded.append(contentsOf: String(character).utf8)
    }
}
