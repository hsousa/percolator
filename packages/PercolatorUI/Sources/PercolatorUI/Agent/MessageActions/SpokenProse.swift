import Foundation
import Markdown

/// What read-aloud speaks for a message: its prose, without code, images, raw HTML or link destinations.
public enum SpokenProse {
    /// One line per paragraph, heading, list item, block quote paragraph and table cell. Inline code and link text are
    /// spoken; fenced and indented code, images, and HTML (block and inline) are skipped. Empty when nothing is left.
    public static func text(fromMarkdown markdown: String) -> String {
        var lines: [String] = []
        collect(Document(parsing: markdown), into: &lines)
        return lines.map(squashed).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whether `text(fromMarkdown:)` would be non-empty, stopping at the first speakable text instead of building it all.
    public static func hasProse(inMarkdown markdown: String) -> Bool {
        containsProse(Document(parsing: markdown))
    }

    private static func containsProse(_ markup: any Markup) -> Bool {
        switch markup {
        case is CodeBlock, is HTMLBlock:
            false
        case is Paragraph, is Heading, is Markdown.Table.Cell:
            !squashed(inline(markup)).isEmpty
        default:
            markup.children.contains(where: containsProse)
        }
    }

    /// Trimmed, with each run of spaces or tabs inside the line made one space.
    private static func squashed(_ line: String) -> String {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    private static func collect(_ markup: any Markup, into lines: inout [String]) {
        switch markup {
        case is CodeBlock, is HTMLBlock:
            return
        case is Paragraph, is Heading, is Markdown.Table.Cell:
            lines.append(inline(markup))
        default:
            for child in markup.children { collect(child, into: &lines) }
        }
    }

    private static func inline(_ markup: any Markup) -> String {
        switch markup {
        case let text as Markdown.Text: return text.string
        case let code as InlineCode: return code.code
        case is SoftBreak, is LineBreak: return " "
        case is InlineHTML, is Markdown.Image: return ""
        default: return markup.children.map(inline).joined()
        }
    }
}

/// Remembers `SpokenProse.hasProse` per row, since the toolbar asks on every render. Keyed by row id with the text's
/// UTF-8 length (cheap, unlike hashing it; a reply's text only changes while it streams, when it has no actions), so it
/// never keeps a closed transcript's replies alive. Bounded: it starts over when full.
@MainActor
public final class SpokenProseCache {
    public static let shared = SpokenProseCache()

    private let capacity: Int
    private var answers: [String: (textLength: Int, hasProse: Bool)] = [:]

    public init(capacity: Int = 256) { self.capacity = capacity }

    public var count: Int { answers.count }

    public func hasProse(rowID: String, markdown: String) -> Bool {
        let textLength = markdown.utf8.count
        if let known = answers[rowID], known.textLength == textLength { return known.hasProse }
        let answer = SpokenProse.hasProse(inMarkdown: markdown)
        if answers[rowID] == nil, answers.count >= capacity { answers.removeAll(keepingCapacity: true) }
        answers[rowID] = (textLength, answer)
        return answer
    }
}
