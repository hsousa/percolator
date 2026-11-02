import CoreFoundation
import Foundation

struct HeadMetadata: Equatable, Sendable {
    var title: String?
    var description: String?
    var siteName: String?
    var author: String?
}

/// Extracts title/description/site/author from an HTML document head. Pure. Single forward scan over the bytes: every
/// search starts at the current position and an unterminated construct ends the scan, so cost is linear in the input.
enum HTMLHeadParser {
    static let titleLimit = 200
    static let descriptionLimit = 300
    /// A `<meta …>` tag longer than this is skipped; a `<title>` body is truncated to this before decoding.
    private static let maxTagBytes = 4096
    private static let maxTitleBytes = 16 * 1024

    static func parse(_ html: String) -> HeadMetadata {
        var meta: [String: String] = [:]
        var titleRaw: String?
        scan(Array(html.utf8)) { token in
            switch token {
            case .meta(let tag):
                let attrs = attributes(tag)
                guard let key = (attrs["property"] ?? attrs["name"])?.lowercased(), let content = attrs["content"] else { return }
                if meta[key] == nil { meta[key] = content }
            case .title(let body):
                if titleRaw == nil { titleRaw = String(decoding: body.prefix(maxTitleBytes), as: UTF8.self) }
            }
        }
        var result = HeadMetadata()
        result.title = (clean(meta["og:title"]) ?? clean(meta["twitter:title"]) ?? clean(titleRaw))
            .map { PlainText.truncated($0, limit: titleLimit) }
        if let desc = meta["og:description"] ?? meta["description"] {
            result.description = PlainText.excerpt(decodeEntities(desc), limit: descriptionLimit)
        }
        result.siteName = clean(meta["og:site_name"])
        result.author = clean(meta["author"]) ?? clean(meta["article:author"])
        return result
    }

    /// `<meta charset=…>` or `http-equiv content-type` charset inside the first 1024 bytes; nil when absent or unknown.
    static func declaredCharset(in prefix: Data) -> String.Encoding? {
        var found: String.Encoding?
        scan(Array(prefix.prefix(1024))) { token in
            guard found == nil, case .meta(let tag) = token else { return }
            let attrs = attributes(tag)
            var name: String?
            if let direct = attrs["charset"] {
                name = direct
            } else if attrs["http-equiv"]?.lowercased() == "content-type", let content = attrs["content"],
                      let match = content.firstMatch(of: /charset\s*=\s*["']?\s*([A-Za-z0-9_:.\-]+)/.ignoresCase()) {
                name = String(match.output.1)
            }
            if let name { found = encoding(named: name) }
        }
        return found
    }

    private static func encoding(named name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name.trimmingCharacters(in: .whitespaces) as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    // MARK: Scanner

    private enum Token {
        case meta(ArraySlice<UInt8>)  // whole tag, without the leading "<meta"
        case title(ArraySlice<UInt8>)  // raw body
    }

    private static let lt = UInt8(ascii: "<")
    private static let gt = UInt8(ascii: ">")

    /// Visits `<meta>` and `<title>` outside comments/script/style, stopping at `</head` or at the first unterminated construct.
    private static func scan(_ bytes: [UInt8], visit: (Token) -> Void) {
        let end = bytes.count
        var pos = 0
        while pos < end {
            guard let open = bytes[pos...].firstIndex(of: lt) else { return }
            if matches(bytes, open, "<!--") {
                guard let close = find(bytes, "-->", from: open + 4) else { return }
                pos = close + 3
            } else if matchesName(bytes, open, "<script") {
                guard let next = skipElement(bytes, open, name: "script") else { return }
                pos = next
            } else if matchesName(bytes, open, "<style") {
                guard let next = skipElement(bytes, open, name: "style") else { return }
                pos = next
            } else if matchesName(bytes, open, "</head") {
                return
            } else if matchesName(bytes, open, "<meta") {
                guard let close = bytes[(open + 5)...].firstIndex(of: gt) else { return }
                if close - open <= maxTagBytes { visit(.meta(bytes[(open + 5)..<close])) }
                pos = close + 1
            } else if matchesName(bytes, open, "<title") {
                guard let tagEnd = bytes[(open + 6)...].firstIndex(of: gt),
                      let close = find(bytes, "</title", from: tagEnd + 1) else { return }
                visit(.title(bytes[(tagEnd + 1)..<close]))
                pos = bytes[close...].firstIndex(of: gt).map { $0 + 1 } ?? end
            } else {
                pos = open + 1
            }
        }
    }

    /// Index just past `</name …>` for the element opening at `open`; nil when unterminated.
    private static func skipElement(_ bytes: [UInt8], _ open: Int, name: String) -> Int? {
        guard let close = find(bytes, "</" + name, from: open + name.utf8.count + 1) else { return nil }
        return bytes[close...].firstIndex(of: gt).map { $0 + 1 }
    }

    private static func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5a ? byte + 32 : byte }

    private static func matches(_ bytes: [UInt8], _ at: Int, _ pattern: String) -> Bool {
        var index = at
        for expected in pattern.utf8 {
            guard index < bytes.count, lower(bytes[index]) == expected else { return false }
            index += 1
        }
        return true
    }

    /// `pattern` (lowercase ASCII) at `at`, followed by a tag-name delimiter (whitespace, `>`, `/`) or the end.
    private static func matchesName(_ bytes: [UInt8], _ at: Int, _ pattern: String) -> Bool {
        guard matches(bytes, at, pattern) else { return false }
        let next = at + pattern.utf8.count
        guard next < bytes.count else { return true }
        return bytes[next] == gt || bytes[next] == UInt8(ascii: "/") || isSpace(bytes[next])
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d || byte == 0x0c
    }

    /// First case-insensitive occurrence of `pattern` (lowercase ASCII) at or after `from`.
    private static func find(_ bytes: [UInt8], _ pattern: String, from: Int) -> Int? {
        let needle = Array(pattern.utf8)
        guard let first = needle.first, bytes.count >= needle.count, from <= bytes.count - needle.count else { return nil }
        var index = from
        let last = bytes.count - needle.count
        while index <= last {
            if lower(bytes[index]) == first, matches(bytes, index, pattern) { return index }
            index += 1
        }
        return nil
    }

    // MARK: Attributes

    /// Hand-rolled `name=value` parser (double, single, or unquoted values); names lowercased, first occurrence wins.
    private static func attributes(_ tag: ArraySlice<UInt8>) -> [String: String] {
        var result: [String: String] = [:]
        var index = tag.startIndex
        let end = tag.endIndex
        func isNameStart(_ b: UInt8) -> Bool { (b | 0x20 >= 0x61 && b | 0x20 <= 0x7a) || b == UInt8(ascii: "_") || b == UInt8(ascii: ":") }
        func isNameByte(_ b: UInt8) -> Bool {
            isNameStart(b) || (b >= 0x30 && b <= 0x39) || b == UInt8(ascii: "-") || b == UInt8(ascii: ".")
        }
        while index < end {
            guard isNameStart(tag[index]) else {
                index += 1
                continue
            }
            let nameStart = index
            while index < end, isNameByte(tag[index]) { index += 1 }
            let name = String(decoding: tag[nameStart..<index], as: UTF8.self).lowercased()
            while index < end, isSpace(tag[index]) { index += 1 }
            guard index < end, tag[index] == UInt8(ascii: "=") else { continue }
            index += 1
            while index < end, isSpace(tag[index]) { index += 1 }
            guard index < end else { break }
            let value: ArraySlice<UInt8>
            let quote = tag[index]
            if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                let valueStart = index + 1
                guard let close = tag[valueStart...].firstIndex(of: quote) else { break }  // unterminated quote: drop the rest
                value = tag[valueStart..<close]
                index = close + 1
            } else {
                let valueStart = index
                while index < end, !isSpace(tag[index]), tag[index] != UInt8(ascii: "\""), tag[index] != UInt8(ascii: "'") { index += 1 }
                value = tag[valueStart..<index]
            }
            if result[name] == nil { result[name] = String(decoding: value, as: UTF8.self) }
        }
        return result
    }

    // MARK: Text

    /// Entities decoded, whitespace collapsed; nil when empty.
    private static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = decodeEntities(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "hellip": "…",
        "ndash": "–", "mdash": "—", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "copy": "©",
    ]

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(/&(#[xX][0-9A-Fa-f]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,9});/) { match in
            let body = String(match.output.1)
            if body.hasPrefix("#") {
                let isHex = body.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let digits = body.dropFirst(isHex ? 2 : 1)
                guard let code = UInt32(digits, radix: isHex ? 16 : 10), code != 0, let scalar = Unicode.Scalar(code) else {
                    return String(match.output.0)
                }
                return String(Character(scalar))
            }
            return named[body] ?? String(match.output.0)
        }
    }
}
