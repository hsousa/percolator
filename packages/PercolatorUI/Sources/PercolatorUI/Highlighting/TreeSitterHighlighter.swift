import Foundation
import SwiftTreeSitter

/// Highlights a whole block per call: blocks and diffs are small and read-only, so no incremental parsing.
public struct TreeSitterHighlighter: CodeHighlighter {
    public init() {}

    public func spans(for code: String, language: String?) -> [HighlightSpan] {
        guard !code.isEmpty, let canonical = Languages.canonical(language),
              let grammar = Languages.grammar(for: canonical)
        else { return [] }
        let parser = Parser()
        guard (try? parser.setLanguage(grammar.language)) != nil,
              let tree = parser.parse(code), let root = tree.rootNode
        else { return [] }

        let cursor = grammar.query.execute(node: root, in: tree)
        let context = Predicate.Context(textProvider: code.predicateTextProvider)
        return Self.spans(cursor.resolve(with: context), length: code.utf16.count)
    }

    /// Spans of `matches`' captures within `length` UTF-16 units, outer ranges first (the editor's range-limited queries
    /// share it, #1170).
    static func spans<Matches: Sequence>(_ matches: Matches, length: Int) -> [HighlightSpan] where Matches.Element == QueryMatch {
        var spans: [(span: HighlightSpan, pattern: Int)] = []
        for match in matches {
            for capture in match.captures {
                guard let name = capture.name, let kind = Self.kind(forCapture: name) else { continue }
                let range = capture.range
                guard range.length > 0, range.location >= 0, range.location + range.length <= length else { continue }
                spans.append((HighlightSpan(range: range.location..<(range.location + range.length), kind: kind), capture.patternIndex))
            }
        }
        // Outer ranges first, so inner (more specific) captures are emitted after and win on overlap. On one range the
        // later query pattern wins (queries list general rules before specific ones: YAML/TOML keys after strings/types);
        // the cursor's own order there isn't by pattern.
        return spans.enumerated().sorted { lhs, rhs in
            let left = lhs.element.span, right = rhs.element.span
            if left.range.lowerBound != right.range.lowerBound { return left.range.lowerBound < right.range.lowerBound }
            if left.range.count != right.range.count { return left.range.count > right.range.count }
            if lhs.element.pattern != rhs.element.pattern { return lhs.element.pattern < rhs.element.pattern }
            return lhs.offset < rhs.offset
        }.map(\.element.span)
    }

    static func kind(forCapture name: String) -> HighlightKind? {
        switch name {
        case "diff.plus", "addition": return .added
        case "diff.minus", "deletion": return .removed
        case "string.special.key", "variable.member", "field": return .property
        case "constructor": return .type
        case "float", "number": return .number
        case "boolean": return .constant
        case "text.title": return .keyword
        case "text.literal", "text.uri", "text.reference": return .string
        case "escape": return .string
        default: break
        }
        let head = name.split(separator: ".").first.map(String.init) ?? name
        switch head {
        case "keyword", "tag": return .keyword
        case "string": return .string
        case "comment": return .comment
        case "number": return .number
        case "function", "method": return .function
        case "type": return .type
        case "property", "attribute": return .property
        case "operator": return .operatorSymbol
        case "punctuation": return .punctuation
        case "constant": return .constant
        default: return nil
        }
    }
}
