import Foundation
import Markdown
import Synchronization
import SwiftUI

/// One top-level piece of an agent message (ADR 0009). Consecutive headings, paragraphs, lists and quotes merge into
/// one `.prose` run (one `Text`, so a selection runs across them); everything else is its own view.
enum AgentMarkdownBlock: Equatable, Sendable {
    case prose(AttributedString)
    /// A fenced or indented code block, without its trailing newline.
    case code(String, language: String?)
    case table(MarkdownTableModel)
    case rule
    /// A paragraph that is only an image in the file-image scheme (`TranscriptFileLinks.scheme`).
    case image(path: String?, caption: String?)
}

/// Marks an inline code span in a prose run (its characters include the thin-space padding).
enum InlineCodeKey: AttributedStringKey {
    typealias Value = Bool
    static let name = "percolator.inlineCode"
}

/// A heading's level on its prose run.
enum HeadingKey: AttributedStringKey {
    typealias Value = Int
    static let name = "percolator.heading"
}

/// Agent Markdown → blocks. swift-markdown parses; this maps what we support, everything else falls back to its
/// children (unknown containers) or its raw text.
enum AgentMarkdown {
    /// How an inline code span is written into an `AttributedString`.
    enum CodeSpans {
        /// `.code` presentation intent, unpadded (table cells: `MarkdownTableView` styles it).
        case intent
        /// Padded with thin spaces and tagged `InlineCodeKey` (prose: `ProseRenderer` draws its chip).
        case chip
    }

    static let thinSpace = "\u{2009}"
    /// Extra space between a prose run's lines (`ProseText`; `RowHeightEstimator.markdownLineHeight` counts it).
    static let lineSpacing = 3.0
    /// The small blank line between two prose blocks, instead of a full body line.
    static let gapFont = Font.system(size: 6)

    /// What ends one prose block's line and separates it from the next: a newline, then a small gap line.
    static let blockGap: AttributedString = {
        var spacer = AttributedString("\n")
        spacer.font = gapFont
        return AttributedString("\n") + spacer
    }()

    /// Blocks of two consecutive pieces of one message, parsed apart: prose meeting prose joins into one run with a
    /// block gap, as one parse of the whole text would build it (`StreamingMarkdown` cuts only between blocks).
    static func joined(_ head: [AgentMarkdownBlock], _ tail: [AgentMarkdownBlock]) -> [AgentMarkdownBlock] {
        guard case .prose(let last)? = head.last, case .prose(let first)? = tail.first else { return head + tail }
        return head.dropLast() + [.prose(last + blockGap + first)] + tail.dropFirst()
    }

    static func parse(_ text: String, imageScheme: String?) -> [AgentMarkdownBlock] {
        var builder = Builder(imageScheme: imageScheme)
        for child in Document(parsing: text).children { builder.block(child, depth: 0, quote: false) }
        builder.flush()
        return builder.out
    }

    /// Inline markup as attributes SwiftUI `Text` draws: emphasis and strikethrough as presentation intents, links as
    /// links, code spans per `codeSpans`.
    static func appendInline(
        _ markup: any Markup, intent: InlinePresentationIntent = [], link: URL? = nil, codeSpans: CodeSpans,
        to text: inout AttributedString
    ) {
        func run(_ string: String, _ intent: InlinePresentationIntent, code: Bool = false) {
            var run = AttributedString(string)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            if let link { run.link = link }
            if code { run[InlineCodeKey.self] = true }
            text += run
        }
        switch markup {
        case let leaf as Markdown.Text: run(leaf.string, intent)
        case let code as InlineCode:
            switch codeSpans {
            case .intent: run(code.code, intent.union(.code))
            case .chip: run(thinSpace + code.code + thinSpace, intent, code: true)
            }
        case is SoftBreak: run(" ", intent)
        case is LineBreak: run("\n", intent)
        case let html as InlineHTML: run(html.rawHTML, intent)
        default:
            var intent = intent
            var link = link
            switch markup {
            case is Emphasis: intent.insert(.emphasized)
            case is Strong: intent.insert(.stronglyEmphasized)
            case is Strikethrough: intent.insert(.strikethrough)
            case let anchor as Markdown.Link: link = anchor.destination.flatMap(URL.init(string:)) ?? link
            default: break  // an image within text shows its alt text (its children)
            }
            for child in markup.children { appendInline(child, intent: intent, link: link, codeSpans: codeSpans, to: &text) }
        }
    }

    private struct Builder {
        let imageScheme: String?
        var out: [AgentMarkdownBlock] = []
        var prose = AttributedString()

        mutating func flush() {
            if !prose.characters.isEmpty { out.append(.prose(prose)) }
            prose = AttributedString()
        }

        /// Ends the current prose line before the next block: with a small gap line between blocks, without one
        /// between list items.
        mutating func separate(gap: Bool = true) {
            guard !prose.characters.isEmpty else { return }
            prose += gap ? AgentMarkdown.blockGap : AttributedString("\n")
        }

        mutating func block(_ markup: any Markup, depth: Int, quote: Bool) {
            switch markup {
            case let heading as Heading:
                separate()
                var line = inline(heading.children)
                line[HeadingKey.self] = heading.level
                prose += quoted(line, quote)
            case let paragraph as Paragraph:
                self.paragraph(paragraph, quote: quote)
            case let list as UnorderedList:
                for (index, element) in list.listItems.enumerated() {
                    item(element, marker: nil, index: index, depth: depth, quote: quote)
                }
            case let list as OrderedList:
                for (index, element) in list.listItems.enumerated() {
                    item(element, marker: "\(Int(list.startIndex) + index). ", index: index, depth: depth, quote: quote)
                }
            case let blockQuote as BlockQuote:
                for child in blockQuote.children { block(child, depth: depth, quote: true) }
            case let code as CodeBlock:
                flush()
                out.append(.code(code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code, language: code.language))
            case let table as Markdown.Table:
                flush()
                out.append(.table(MarkdownTableModel(table)))
            case is ThematicBreak:
                flush()
                out.append(.rule)
            case let html as HTMLBlock:
                separate()
                let raw = html.rawHTML.hasSuffix("\n") ? String(html.rawHTML.dropLast()) : html.rawHTML
                prose += quoted(AttributedString(raw), quote)
            default:
                for child in markup.children { block(child, depth: depth, quote: quote) }
            }
        }

        /// A list item: its marker and first paragraph on one line, later children as blocks one level deeper.
        /// `marker` nil = a bullet (alternating by depth); a task item's checkbox replaces either.
        mutating func item(_ item: ListItem, marker: String?, index: Int, depth: Int, quote: Bool) {
            separate(gap: index == 0 && depth == 0)
            var lead = String(repeating: "    ", count: depth)
            switch item.checkbox {
            case .checked?: lead += "☑︎ "
            case .unchecked?: lead += "☐ "
            case nil: lead += marker ?? (depth.isMultiple(of: 2) ? "•  " : "◦  ")
            }
            var leadText = AttributedString(lead)
            leadText.foregroundColor = .secondary
            var children = Array(item.children)
            var line = leadText
            if let paragraph = children.first as? Paragraph {
                line += inline(paragraph.children)
                children.removeFirst()
            }
            prose += quoted(line, quote)
            for child in children { block(child, depth: depth + 1, quote: quote) }
        }

        /// A paragraph; each file image in it is an `.image` block, the text around it prose (cmark makes consecutive
        /// image lines one paragraph).
        mutating func paragraph(_ paragraph: Paragraph, quote: Bool) {
            var segment = AttributedString()
            for child in paragraph.children {
                if let image = fileImage(child) {
                    addSegment(segment, quote: quote)
                    segment = AttributedString()
                    flush()
                    out.append(image)
                } else {
                    AgentMarkdown.appendInline(child, codeSpans: .chip, to: &segment)
                }
            }
            addSegment(segment, quote: quote)
        }

        /// Text of a paragraph up to or after a file image, without the spaces and breaks next to the image.
        private mutating func addSegment(_ segment: AttributedString, quote: Bool) {
            // A code span's thin-space padding is part of its chip, not space to trim.
            func kept(_ character: Character) -> Bool { !character.isWhitespace || String(character) == AgentMarkdown.thinSpace }
            let chars = segment.characters
            guard let first = chars.firstIndex(where: kept), let last = chars.lastIndex(where: kept) else { return }
            separate()
            prose += quoted(AttributedString(segment[first ... last]), quote)
        }

        /// Quoted text: a bar at the start of each of its lines, secondary colour except on links.
        func quoted(_ text: AttributedString, _ quote: Bool) -> AttributedString {
            guard quote else { return text }
            var bar = AttributedString("▍ ")
            bar.foregroundColor = .secondary.opacity(0.5)
            var body = text
            for (link, range) in body.runs[AttributeScopes.FoundationAttributes.LinkAttribute.self] where link == nil {
                body[range].foregroundColor = .secondary
            }
            let breaks = body.characters.indices.filter { body.characters[$0] == "\n" }
            for index in breaks.reversed() {
                let next = body.characters.index(after: index)
                if next < body.endIndex { body.insert(bar, at: next) }
            }
            return bar + body
        }

        func fileImage(_ markup: any Markup) -> AgentMarkdownBlock? {
            guard let imageScheme, let image = markup as? Markdown.Image,
                  let source = image.source, source.hasPrefix(imageScheme + ":") else { return nil }
            return .image(path: URL(string: source).flatMap(TranscriptFileLinks.path(ofLink:)), caption: image.plainText)
        }

        func inline(_ children: MarkupChildren) -> AttributedString {
            var text = AttributedString()
            for child in children { AgentMarkdown.appendInline(child, codeSpans: .chip, to: &text) }
            return text
        }
    }
}

/// Parsed blocks by message text, so a row re-hosted or re-rendered never parses again. Thread-safe (NSCache), so
/// parsing ahead off the main thread (#556) can fill it.
final class MarkdownBlockCache: @unchecked Sendable {  // NSCache is thread-safe; `parseCount` is a Mutex.
    /// Cost = text UTF-8 bytes × `costPerByte` (key copy + attributed runs), so a long session of big replies stays
    /// bounded (`TranscriptFileLinks` rewrites cap at 8 MB the same way).
    static let shared = MarkdownBlockCache(countLimit: 2000, totalCostLimit: 64 << 20)
    static let costPerByte = 8

    private final class Box: Sendable {
        let blocks: [AgentMarkdownBlock]
        init(_ blocks: [AgentMarkdownBlock]) { self.blocks = blocks }
    }

    private let cache = NSCache<NSString, Box>()
    private let parseCount = Mutex(0)

    init(countLimit: Int, totalCostLimit: Int = 0) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    /// How many texts this cache has parsed (misses).
    var parses: Int { parseCount.withLock { $0 } }

    func blocks(_ text: String, imageScheme: String?) -> [AgentMarkdownBlock] {
        let key = "\(imageScheme ?? "")|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        let blocks = AgentMarkdown.parse(text, imageScheme: imageScheme)
        parseCount.withLock { $0 += 1 }
        cache.setObject(Box(blocks), forKey: key, cost: text.utf8.count * Self.costPerByte)
        return blocks
    }
}
