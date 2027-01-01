import Foundation

/// The old-style property list `project.pbxproj` is written in. An own parser with a depth limit: the files are hostile,
/// and Foundation's recurses as deep as they say.
indirect enum OpenStepPlist: Equatable {
    case string(String)
    case array([OpenStepPlist])
    case dictionary([String: OpenStepPlist])

    static let maxDepth = 32

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var array: [OpenStepPlist]? { if case .array(let value) = self { value } else { nil } }
    var dictionary: [String: OpenStepPlist]? { if case .dictionary(let value) = self { value } else { nil } }
    subscript(key: String) -> OpenStepPlist? { dictionary?[key] }

    /// Nil for anything malformed or nested deeper than `maxDepth`.
    static func parse(_ data: Data) -> OpenStepPlist? {
        var parser = Parser(bytes: [UInt8](data))
        return parser.value(depth: 0)
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func value(depth: Int) -> OpenStepPlist? {
            guard depth <= OpenStepPlist.maxDepth else { return nil }
            skipBlanks()
            switch current {
            case UInt8(ascii: "{"):
                index += 1
                var result: [String: OpenStepPlist] = [:]
                while !take(UInt8(ascii: "}")) {
                    guard let key = text(), take(UInt8(ascii: "=")), let value = value(depth: depth + 1), take(UInt8(ascii: ";")) else { return nil }
                    result[key] = value
                }
                return .dictionary(result)
            case UInt8(ascii: "("):
                index += 1
                var result: [OpenStepPlist] = []
                while !take(UInt8(ascii: ")")) {
                    guard let value = value(depth: depth + 1) else { return nil }
                    result.append(value)
                    if !take(UInt8(ascii: ",")) {
                        guard take(UInt8(ascii: ")")) else { return nil }
                        break
                    }
                }
                return .array(result)
            default:
                return text().map { .string($0) }
            }
        }

        /// Takes `byte` when it comes next after blanks.
        private mutating func take(_ byte: UInt8) -> Bool {
            skipBlanks()
            guard current == byte else { return false }
            index += 1
            return true
        }

        /// Skips white space and both kinds of comment.
        private mutating func skipBlanks() {
            while let byte = current {
                let next = index + 1 < bytes.count ? bytes[index + 1] : 0
                if byte == 0x20 || (0x09...0x0D).contains(byte) {
                    index += 1
                } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "/") {
                    while let byte = current, byte != 0x0A { index += 1 }
                } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "*") {
                    index += 2
                    while index < bytes.count, !(bytes[index] == UInt8(ascii: "/") && bytes[index - 1] == UInt8(ascii: "*")) { index += 1 }
                    index += 1
                } else {
                    return
                }
            }
        }

        private mutating func text() -> String? {
            skipBlanks()
            guard let first = current else { return nil }
            return first == UInt8(ascii: "\"") || first == UInt8(ascii: "'") ? quoted(first) : bare()
        }

        private mutating func bare() -> String? {
            let start = index
            while let byte = current, Self.isBare(byte) { index += 1 }
            return index > start ? String(bytes: bytes[start..<index], encoding: .utf8) : nil
        }

        private static func isBare(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
            default: "_$/:.-".utf8.contains(byte)
            }
        }

        private mutating func quoted(_ quote: UInt8) -> String? {
            index += 1
            var result: [UInt8] = []
            while let byte = current {
                index += 1
                if byte == quote { return String(bytes: result, encoding: .utf8) }
                guard byte == UInt8(ascii: "\\") else { result.append(byte); continue }
                guard let escaped = current else { return nil }
                index += 1
                switch escaped {
                case UInt8(ascii: "n"): result.append(0x0A)
                case UInt8(ascii: "t"): result.append(0x09)
                case UInt8(ascii: "U"):
                    // `\Uxxxx`, a UTF-16 unit; half a pair has no meaning here.
                    guard index + 4 <= bytes.count, let hex = String(bytes: bytes[index..<index + 4], encoding: .utf8),
                          let unit = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(unit) else { return nil }
                    index += 4
                    result += Array(String(Character(scalar)).utf8)
                default: result.append(escaped)
                }
            }
            return nil
        }
    }
}
