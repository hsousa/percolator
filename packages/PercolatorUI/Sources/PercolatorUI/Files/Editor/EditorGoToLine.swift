import Foundation

/// Go to line (#1171): the palette's `:line` / `:line:column` query and where it lands in an editor's text. Lines and
/// columns are 1-based like the strip's `Ln X, Col Y` (a column counts UTF-16 units); anything out of range clamps.
public enum EditorGoToLine {
    /// What the query asks for, unclamped (`Int.max` for a number too large to hold).
    public struct Request: Equatable, Sendable {
        public let line: Int
        public let column: Int?

        public init(line: Int, column: Int?) {
            self.line = line
            self.column = column
        }
    }

    /// Where a request lands: the clamped line and column and their UTF-16 offset.
    public struct Target: Equatable, Sendable {
        public let line: Int
        public let column: Int
        public let location: Int

        public init(line: Int, column: Int, location: Int) {
            self.line = line
            self.column = column
            self.location = location
        }
    }

    /// `:120` or `:120:4` (surrounding whitespace ignored); nil for anything else, `:` alone included.
    public static func parse(_ query: String) -> Request? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(":") else { return nil }
        let parts = trimmed.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard (1 ... 2).contains(parts.count), let line = number(parts[0]) else { return nil }
        guard parts.count == 2 else { return Request(line: line, column: nil) }
        guard let column = number(parts[1]) else { return nil }
        return Request(line: line, column: column)
    }

    /// ASCII digits only; too many for an `Int` = `Int.max` (clamps like any other line past the end).
    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }) else { return nil }
        return Int(text) ?? .max
    }

    /// `request` clamped to `text` (indexed by `lines`): line 1…last, column 1…the line's end (before its break); a column
    /// inside a surrogate pair moves back to the pair's start.
    public static func target(_ request: Request, lines: EditorLineIndex, text: NSString) -> Target {
        let line = max(1, min(request.line, lines.lineCount))
        let start = lines.start(ofLine: line - 1)
        let end = lines.end(ofLine: line - 1)
        var location = start + max(0, min((request.column ?? 1) - 1, end - start))
        if location > start, location < text.length, UTF16.isTrailSurrogate(text.character(at: location)),
           UTF16.isLeadSurrogate(text.character(at: location - 1)) {
            location -= 1
        }
        return Target(line: line, column: location - start + 1, location: location)
    }
}
