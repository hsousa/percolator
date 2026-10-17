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

        let length = code.utf16.count
        let cursor = grammar.query.execute(node: root, in: tree)
        let context = Predicate.Context(textProvider: code.predicateTextProvider)
        var spans: [HighlightSpan] = []
        for match in cursor.resolve(with: context) {
            for capture in match.captures {
                guard let name = capture.name, let kind = Self.kind(forCapture: name) else { continue }
                let range = capture.range
                guard range.length > 0, range.location >= 0, range.location + range.length <= length else { continue }
                spans.append(HighlightSpan(range: range.location..<(range.location + range.length), kind: kind))
            }
        }
        // Outer ranges first, so inner (more specific) captures are emitted after and win on overlap.
        return spans.enumerated().sorted { lhs, rhs in
            if lhs.element.range.lowerBound != rhs.element.range.lowerBound {
                return lhs.element.range.lowerBound < rhs.element.range.lowerBound
            }
            if lhs.element.range.count != rhs.element.range.count {
                return lhs.element.range.count > rhs.element.range.count
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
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
        case "keyword": return .keyword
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
