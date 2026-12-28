import Foundation

/// A Markdown link or image destination written with bare spaces (#1664): `![shot](/Users/me/Table For Four/shot.png)`.
/// CommonMark ends a bare destination at a space, so no parser reports it. The ONE scan for both sides: the app links the
/// file, the daemon counts it as named (ADR 0004). Purely textual: code and prose match too, callers decide.
public struct SpacedLinkDestination: Equatable, Sendable {
    /// UTF-8 offsets of what stands between the parentheses.
    public var range: Range<Int>
    /// The destination without its title and backslash escapes (`\(`, a shell's `\ `).
    public var destination: String

    /// A longer destination is never a file (`PATH_MAX`).
    static let maxBytes = 4096

    /// In source order; nested ones overlap.
    public static func all(in text: String) -> [SpacedLinkDestination] {
        guard text.contains("](") else { return [] }
        let bytes = Array(text.utf8)
        var found: [SpacedLinkDestination] = []
        for index in bytes.indices.dropLast() where bytes[index] == UInt8(ascii: "]") && bytes[index + 1] == UInt8(ascii: "(") {
            guard let end = closingParenthesis(from: index + 2, in: bytes) else { continue }
            let range = (index + 2)..<end
            guard bytes[range].contains(where: { $0 == UInt8(ascii: " ") || $0 >= 0x80 }),
                  let destination = destination(String(decoding: bytes[range], as: UTF8.self)) else { continue }
            found.append(SpacedLinkDestination(range: range, destination: destination))
        }
        return found
    }

    private static func destination(_ source: String) -> String? {
        var raw = source[...]
        if let title = raw.firstMatch(of: titleSuffix) { raw = raw[..<title.range.lowerBound] }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.first != "<", trimmed.contains(where: \.isWhitespace) else { return nil }
        return trimmed.replacing(escape) { String($0.output.1) }
    }

    /// The `)` closing a destination on its line, past balanced pairs.
    private static func closingParenthesis(from start: Int, in bytes: [UInt8]) -> Int? {
        var depth = 0
        var index = start
        while index < min(bytes.count, start + maxBytes) {
            switch bytes[index] {
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"): return nil
            case UInt8(ascii: "\\"): if index + 1 < bytes.count, bytes[index + 1] != UInt8(ascii: "\n") { index += 1 }
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"):
                if depth == 0 { return index }
                depth -= 1
            default: break
            }
            index += 1
        }
        return nil
    }

    nonisolated(unsafe) private static let titleSuffix = #/\s+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')\s*$/#
    /// A backslash before ASCII punctuation or a space.
    nonisolated(unsafe) private static let escape = #/\\([ -\/:-@\[-`{-~])/#
}
