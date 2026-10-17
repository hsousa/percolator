import Foundation

public enum HighlightKind: Sendable, Hashable {
    case keyword, string, comment, number, function, type, property, operatorSymbol, punctuation, constant, added, removed, plain
}

public struct HighlightSpan: Equatable, Sendable {
    /// UTF-16 offsets into the highlighted string.
    public let range: Range<Int>
    public let kind: HighlightKind
    public init(range: Range<Int>, kind: HighlightKind) {
        self.range = range
        self.kind = kind
    }
}

/// Syntax highlighting for code blocks and diffs. Unknown languages return no spans (monochrome).
public protocol CodeHighlighter: Sendable {
    func spans(for code: String, language: String?) -> [HighlightSpan]
}
