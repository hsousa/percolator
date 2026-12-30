import Foundation
import Markdown
import PercolatorProtocol
import Synchronization
import SwiftUI

/// One top-level piece of an agent message (ADR 0009, 0010). Consecutive headings, paragraphs, lists and quotes are one
/// `.prose` block of rows; everything else is its own view.
enum AgentMarkdownBlock: Equatable, Sendable {
    case prose([ProseRow])
    /// A fenced or indented code block, without its trailing newline.
    case code(String, language: String?)
    case table(MarkdownTableModel)
    case rule
    /// A paragraph that is only an image in the file-image scheme (`TranscriptFileLinks.scheme`).
    case image(path: String?, caption: String?)
    /// An http(s) image of a panel's text (`Style.verbatim` only, ADR 0071).
    case remoteImage(MarkdownRemoteImage)
}

/// One row of a prose block, drawn as one `Text` (ADR 0010): a run of headings and paragraphs at one indent (a
/// selection runs across them), or a list item's first paragraph beside its marker. Wrapped lines start under the
/// row's text, at `textX`.
struct ProseRow: Hashable, Sendable {
    var text: AttributedString
    /// Points before the marker column (list nesting, quote inset).
    var leading = 0.0
    /// A list item's marker (`•`, `◦`, `3.`, `☑︎`, `☐`), drawn secondary and trailing-aligned in `markerColumn`.
    var marker: String?
    /// Width of the marker column: the widest marker of the row's list plus a gap; 0 without a marker.
    var markerColumn = 0.0
    /// Where the quote bar is drawn; nil: not quoted.
    var quoteBar: Double?
    /// A block gap above the row (`ProseRows.space`: paragraph or heading); else the list item spacing.
    var gap = false

    init(_ text: AttributedString, leading: Double = 0, marker: String? = nil, markerColumn: Double = 0,
         quoteBar: Double? = nil, gap: Bool = false) {
        self.text = text
        self.leading = leading
        self.marker = marker
        self.markerColumn = markerColumn
        self.quoteBar = quoteBar
        self.gap = gap
    }

    /// Where the row's text, and each of its wrapped lines, starts.
    var textX: Double { leading + markerColumn }

    /// `next` continues this row's `Text`: neither has a marker and both sit at the same indent and quote.
    func takes(_ next: ProseRow) -> Bool {
        marker == nil && next.marker == nil && leading == next.leading && quoteBar == next.quoteBar
    }
}

/// Marks an inline code span in a prose run (its characters include the no-break-space padding).
enum InlineCodeKey: AttributedStringKey {
    typealias Value = Bool
    static let name = "percolator.inlineCode"
}

/// A heading's level on its prose run.
enum HeadingKey: AttributedStringKey {
    typealias Value = Int
    static let name = "percolator.heading"
}

/// The blank line between two prose blocks joined in one `Text`, with what it separates: `AgentMarkdown.text` sizes it
/// for the body size (#660), so it scales with Dynamic Type though the parse is cached.
enum GapKey: AttributedStringKey {
    typealias Value = ProseGap
    static let name = "percolator.gap"
}

/// Agent Markdown → blocks. swift-markdown parses; this maps what we support, everything else falls back to its
/// children (unknown containers) or its raw text.
enum AgentMarkdown {
    /// How an inline code span is written into an `AttributedString`.
    enum CodeSpans {
        /// `.code` presentation intent, unpadded (table cells: `MarkdownTableView` styles it).
        case intent
        /// Padded with narrow no-break spaces and tagged `InlineCodeKey` (prose: `ProseRenderer` draws its chip).
        case chip
    }

    /// A chip's padding each side: NARROW NO-BREAK SPACE (thin-space width, glues to the code), so a line never
    /// breaks between the padding and the code (a lone pad at a line's end, the code on the next).
    static let chipPad = "\u{202F}"

    /// What ends one prose block's line and separates it from the next: a newline, then a blank line tagged `GapKey`
    /// (`TranscriptType.gapLineHeight` high once drawn).
    static func blockGap(_ gap: ProseGap) -> AttributedString {
        var spacer = AttributedString("\n")
        spacer[GapKey.self] = gap
        return AttributedString("\n") + spacer
    }

    /// What separates prose `last` from `next`: the space above a heading wins over the space below one.
    static func gap(after last: AttributedString, before next: AttributedString) -> ProseGap {
        if next.runs.first?[HeadingKey.self] != nil { return .beforeHeading }
        if last.runs.last?[HeadingKey.self] != nil { return .afterHeading }
        return .paragraph
    }

    /// The body size marker columns and insets are designed at; `ProseRows` scales them to the actual one.
    static let markerDesignBodySize = 13.0
    /// Marker columns (fixed widths: nothing measures text in a cell, ADR 0009). Space between marker and text.
    static let markerGap = 6.0
    /// A digit or `.` of an ordered marker (monospaced digits at body size).
    static let markerCharWidth = 8.0
    static let bulletColumn = 20.0
    static let taskColumn = 22.0
    /// Quote bar width, and the bar plus the space after it before the quoted text.
    static let quoteBarWidth = 3.0
    static let quoteInset = 12.0

    /// Blocks of two consecutive pieces of one message, parsed apart, as one parse of the whole text would build them
    /// (`StreamingMarkdown` cuts only between blocks): prose meeting prose is one block; its two rows at the cut join
    /// into one `Text` with a block gap when the first takes the second, else the second row keeps a gap above.
    static func joined(_ head: [AgentMarkdownBlock], _ tail: [AgentMarkdownBlock]) -> [AgentMarkdownBlock] {
        guard case .prose(var rows)? = head.last, case .prose(var next)? = tail.first,
              let last = rows.last, let first = next.first else { return head + tail }
        if last.takes(first) {
            rows[rows.count - 1].text = last.text + blockGap(gap(after: last.text, before: first.text)) + first.text
            next.removeFirst()
        } else {
            next[0].gap = true
        }
        return head.dropLast() + [.prose(rows + next)] + tail.dropFirst()
    }

    /// How the source's own characters read.
    enum Style: Sendable {
        /// Agent text: a line break in a paragraph is a space, `--` and quotes become typographic.
        case prose
        /// A panel's text (#1659), as issue trackers draw it: a line break stays, punctuation stays as written (a bare URL
        /// or a flag keeps its `--`); remote images and `<img>` tags are blocks (#1663).
        case verbatim
    }

    /// Text nested too deep to parse (`MarkdownNesting`) is one plain paragraph.
    static func parse(_ text: String, imageScheme: String?, style: Style = .prose) -> [AgentMarkdownBlock] {
        MarkdownNesting.parse(text) {
            var builder = Builder(imageScheme: imageScheme, softBreak: style == .verbatim ? "\n" : " ", remoteImages: style == .verbatim)
            let document = Document(parsing: text, options: style == .verbatim ? [.disableSmartOpts] : [])
            for child in document.children { builder.block(child, depth: 0, at: Place()) }
            builder.flush()
            return builder.out
        } ?? [.prose([ProseRow(AttributedString(text))])]
    }

    /// Inline markup as attributes SwiftUI `Text` draws: emphasis and strikethrough as presentation intents, links as
    /// links, code spans per `codeSpans`. `imgTags`: an `<img>` tag of a remote image reads as a Markdown one, not as its text.
    static func appendInline(
        _ markup: any Markup, intent: InlinePresentationIntent = [], link: URL? = nil, codeSpans: CodeSpans, softBreak: String = " ",
        imgTags: Bool = false, to text: inout AttributedString
    ) {
        func run(_ string: String, _ intent: InlinePresentationIntent, code: Bool = false) {
            var run = AttributedString(string)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            if let link { run.link = link }
            if code { run[InlineCodeKey.self] = true }
            text += run
        }
        switch markup {
        case let leaf as Markdown.Text:
            if link == nil, leaf.string.contains("://") {
                for piece in bareURLPieces(leaf.string) {
                    var part = AttributedString(piece.text)
                    if !intent.isEmpty { part.inlinePresentationIntent = intent }
                    if let url = piece.url { part.link = url }
                    text += part
                }
            } else {
                run(leaf.string, intent)
            }
        case let code as InlineCode:
            switch codeSpans {
            case .intent: run(code.code, intent.union(.code))
            case .chip: run(chipPad + code.code + chipPad, intent, code: true)
            }
        case is SoftBreak: run(softBreak, intent)
        case is LineBreak: run("\n", intent)
        case let html as InlineHTML:
            if imgTags, var image = MarkdownRemoteImage.images(in: html)?.first {
                image.link = link
                var label = image.text
                if !intent.isEmpty { label.inlinePresentationIntent = intent }
                text += label
            } else {
                run(html.rawHTML, intent)
            }
        default:
            var intent = intent
            var link = link
            var remoteHost: String?
            switch markup {
            case is Emphasis: intent.insert(.emphasized)
            case is Strong: intent.insert(.stronglyEmphasized)
            case is Strikethrough: intent.insert(.strikethrough)
            case let anchor as Markdown.Link: link = anchor.destination.flatMap(URL.init(string:)) ?? link
            case let image as Markdown.Image where link == nil:
                // ADR 0007: never fetched. A bare http(s) image is its alt text and host, linked to its source.
                if let source = remoteImageSource(image.source) {
                    link = source.url
                    remoteHost = source.host
                }
            default: break  // any other image shows its alt text (its children); one inside a link keeps that link
            }
            for child in markup.children {
                appendInline(child, intent: intent, link: link, codeSpans: codeSpans, softBreak: softBreak, imgTags: imgTags, to: &text)
            }
            if let remoteHost, let image = markup as? Markdown.Image {
                var label = AttributedString(image.plainText.allSatisfy(\.isWhitespace) ? remoteHost : " (\(remoteHost))")
                if !intent.isEmpty { label.inlinePresentationIntent = intent }
                label.link = link
                text += label
            }
        }
    }

    private static let urlDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// `string` split into plain pieces and bare `http(s)://` URLs the author left unlinked (pure, so streamed and
    /// finished parses agree). Only an explicit scheme links: no `www.` guesses, no emails.
    static func bareURLPieces(_ string: String) -> [(text: String, url: URL?)] {
        guard let detector = urlDetector else { return [(string, nil)] }
        let whole = NSRange(string.startIndex..., in: string)
        var pieces: [(text: String, url: URL?)] = []
        var cursor = string.startIndex
        for match in detector.matches(in: string, range: whole) {
            guard let range = Range(match.range, in: string), let url = match.url,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  string[range].lowercased().hasPrefix(scheme + "://"), url.host() != nil else { continue }
            if range.lowerBound > cursor { pieces.append((String(string[cursor..<range.lowerBound]), nil)) }
            pieces.append((String(string[range]), url))
            cursor = range.upperBound
        }
        if cursor < string.endIndex { pieces.append((String(string[cursor...]), nil)) }
        return pieces
    }

    /// `source` as an http(s) URL with a host, the only images that would fetch from the network. The host stays
    /// percent-encoded so an encoded control or bidi character can't spoof the label.
    static func remoteImageSource(_ source: String?) -> (url: URL, host: String)? {
        guard let source, let url = URL(string: source), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(percentEncoded: true), !host.isEmpty else { return nil }
        return (url, host)
    }

    /// Where a block's rows sit: their indent and quote bar.
    private struct Place {
        var leading = 0.0
        var quoteBar: Double?

        /// Inside a quote: one bar, where the outermost quote starts; the text inset past it.
        var quoted: Place { Place(leading: leading + AgentMarkdown.quoteInset, quoteBar: quoteBar ?? leading) }

        /// A list item's later children: under the item's text.
        func nested(_ column: Double) -> Place { Place(leading: leading + column, quoteBar: quoteBar) }
    }

    private struct Builder {
        let imageScheme: String?
        let softBreak: String
        let remoteImages: Bool
        var out: [AgentMarkdownBlock] = []
        var rows: [ProseRow] = []

        mutating func flush() {
            if !rows.isEmpty { out.append(.prose(rows)) }
            rows = []
        }

        /// Adds prose at `place`: onto the last row's `Text` when that row takes it (a block gap between), else as a
        /// new row, with a block gap above unless `gap` is false (list items after the first). Quoted text is
        /// secondary except on links.
        mutating func add(_ text: AttributedString, at place: Place, marker: String? = nil, column: Double = 0, gap: Bool = true) {
            var body = text
            if place.quoteBar != nil {
                for (link, range) in body.runs[AttributeScopes.FoundationAttributes.LinkAttribute.self] where link == nil {
                    body[range].foregroundColor = .secondary
                }
            }
            let row = ProseRow(body, leading: place.leading, marker: marker, markerColumn: column, quoteBar: place.quoteBar,
                               gap: gap && !rows.isEmpty)
            if let last = rows.last, last.takes(row) {
                rows[rows.count - 1].text += AgentMarkdown.blockGap(AgentMarkdown.gap(after: last.text, before: body)) + body
            } else {
                rows.append(row)
            }
        }

        mutating func block(_ markup: any Markup, depth: Int, at place: Place) {
            switch markup {
            case let heading as Heading:
                var line = inline(heading.children)
                line[HeadingKey.self] = heading.level
                add(line, at: place)
            case let paragraph as Paragraph:
                self.paragraph(paragraph, at: place)
            case let list as UnorderedList:
                let items = Array(list.listItems)
                let column = Self.column(items, digits: nil)
                for (index, element) in items.enumerated() {
                    item(element, marker: depth.isMultiple(of: 2) ? "•" : "◦", column: column, gap: index == 0 && depth == 0,
                         depth: depth, at: place)
                }
            case let list as OrderedList:
                let items = Array(list.listItems)
                let start = Int(list.startIndex)
                let column = Self.column(items, digits: "\(start + max(items.count - 1, 0)).".count)
                for (index, element) in items.enumerated() {
                    item(element, marker: "\(start + index).", column: column, gap: index == 0 && depth == 0, depth: depth, at: place)
                }
            case let blockQuote as BlockQuote:
                for child in blockQuote.children { block(child, depth: depth, at: place.quoted) }
            case let code as CodeBlock:
                flush()
                // swift-markdown's `language` is the whole info string (`python filename=app.py`): CommonMark's language is its
                // first word, which the highlighter, its cache key and the code block header all key on.
                let language = code.language?.split(whereSeparator: \.isWhitespace).first.map(String.init)
                out.append(.code(code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code, language: language))
            case let table as Markdown.Table:
                flush()
                out.append(.table(MarkdownTableModel(table, imgTags: remoteImages)))
            case is ThematicBreak:
                flush()
                out.append(.rule)
            case let html as HTMLBlock:
                let raw = html.rawHTML.hasSuffix("\n") ? String(html.rawHTML.dropLast()) : html.rawHTML
                if remoteImages { self.html(raw, at: place) } else { add(AttributedString(raw), at: place) }
            default:
                for child in markup.children { block(child, depth: depth, at: place) }
            }
        }

        /// A list's marker column: its widest ordered marker (`digits` characters) or a bullet, a checkbox if any item
        /// has one.
        static func column(_ items: [ListItem], digits: Int?) -> Double {
            var width = digits.map { max(Double($0) * AgentMarkdown.markerCharWidth + AgentMarkdown.markerGap, AgentMarkdown.bulletColumn) }
                ?? AgentMarkdown.bulletColumn
            if items.contains(where: { $0.checkbox != nil }) { width = max(width, AgentMarkdown.taskColumn) }
            return width
        }

        /// A list item: its marker and first paragraph as one row, later children as blocks under its text, one level
        /// deeper. A task item's checkbox replaces the marker.
        mutating func item(_ item: ListItem, marker: String, column: Double, gap: Bool, depth: Int, at place: Place) {
            let shown = switch item.checkbox {
            case .checked?: "☑︎"
            case .unchecked?: "☐"
            case nil: marker
            }
            var children = Array(item.children)
            var line = AttributedString()
            var after: [Segment] = []
            if let paragraph = children.first as? Paragraph {
                if remoteImages {
                    after = segments(paragraph)
                    if case .text(let text)? = after.first {
                        line = text
                        after.removeFirst()
                    }
                } else {
                    line = inline(paragraph.children)
                }
                children.removeFirst()
            }
            add(line, at: place, marker: shown, column: column, gap: gap)
            for segment in after { self.add(segment, at: place.nested(column)) }
            for child in children { block(child, depth: depth + 1, at: place.nested(column)) }
        }

        /// A piece of a paragraph: its images are blocks, the text around them prose (cmark makes consecutive image lines
        /// one paragraph).
        enum Segment {
            case text(AttributedString)
            case image(AgentMarkdownBlock)
        }

        mutating func paragraph(_ paragraph: Paragraph, at place: Place) {
            for segment in segments(paragraph) { add(segment, at: place) }
        }

        mutating func add(_ segment: Segment, at place: Place) {
            switch segment {
            case .text(let text): add(text, at: place)
            case .image(.remoteImage(let image)): add(image, at: place)
            case .image(let block):
                flush()
                out.append(block)
            }
        }

        private mutating func add(_ image: MarkdownRemoteImage, at place: Place) {
            var image = image
            image.leading = place.leading
            image.quoteBar = place.quoteBar
            flush()
            out.append(.remoteImage(image))
        }

        func segments(_ paragraph: Paragraph) -> [Segment] {
            var segments: [Segment] = []
            var text = AttributedString()
            for child in paragraph.children {
                let images = fileImage(child).map { [$0] } ?? (remoteImages ? MarkdownRemoteImage.images(in: child)?.map { .remoteImage($0) } : nil)
                if let images {
                    // Without the spaces and breaks next to the image.
                    if let text = trimmed(text) { segments.append(.text(text)) }
                    text = AttributedString()
                    segments += images.map { .image($0) }
                } else {
                    AgentMarkdown.appendInline(child, codeSpans: .chip, softBreak: softBreak, imgTags: remoteImages, to: &text)
                }
            }
            if let text = trimmed(text) { segments.append(.text(text)) }
            return segments
        }

        private func trimmed(_ text: AttributedString) -> AttributedString? {
            // A code span's no-break-space padding is part of its chip, not space to trim.
            func kept(_ character: Character) -> Bool { !character.isWhitespace || String(character) == AgentMarkdown.chipPad }
            let chars = text.characters
            guard let first = chars.firstIndex(where: kept), let last = chars.lastIndex(where: kept) else { return nil }
            return AttributedString(text[first ... last])
        }

        /// A block of HTML in a panel's text: its `<img>` tags are images, everything else stays as written.
        private mutating func html(_ raw: String, at place: Place) {
            var text = ""
            func shown(_ text: String) -> AttributedString? { trimmed(AttributedString(text)) }
            for piece in HTMLImageTag.pieces(of: raw) {
                switch piece {
                case .text(let string): text += string
                case .tag(let tag, let source):
                    guard let image = MarkdownRemoteImage(tag) else {
                        text += source
                        continue
                    }
                    if let text = shown(text) { add(text, at: place) }
                    text = ""
                    add(image, at: place)
                }
            }
            if let text = shown(text) { add(text, at: place) }
        }

        func fileImage(_ markup: any Markup) -> AgentMarkdownBlock? {
            guard let imageScheme, let image = markup as? Markdown.Image,
                  let source = image.source, source.hasPrefix(imageScheme + ":") else { return nil }
            return .image(path: URL(string: source).flatMap(TranscriptFileLinks.path(ofLink:)), caption: image.plainText)
        }

        func inline(_ children: MarkupChildren) -> AttributedString {
            var text = AttributedString()
            for child in children { AgentMarkdown.appendInline(child, codeSpans: .chip, softBreak: softBreak, imgTags: remoteImages, to: &text) }
            return text
        }
    }
}

/// Parsed blocks by message text, so a row re-hosted or re-rendered never parses again. Thread-safe (NSCache):
/// `MarkdownParses` and `MarkdownPrewarm` fill it off the main thread (#556, #629); views only look up (`cached`).
/// Keyed by a hash of the text (`Key`: no copy per lookup); the entry holds the text, so a collision is a miss. A hit
/// costs no file-link rewrite either.
final class MarkdownBlockCache: @unchecked Sendable {  // NSCache is thread-safe; the counts are a Mutex.
    /// Cost = text UTF-8 bytes × `costPerByte` (text + attributed runs), so a long session of big replies stays
    /// bounded.
    static let shared = MarkdownBlockCache(countLimit: 2000, totalCostLimit: 64 << 20)
    /// Panel details (#1659): their own, as the same text parses differently.
    static let panels = MarkdownBlockCache(countLimit: 200, totalCostLimit: 16 << 20, style: .verbatim)
    static let costPerByte = 8

    /// A text's entry: a hash of its UTF-8 bytes, its length and whether its files link. Built per lookup without
    /// copying the text.
    final class Key: NSObject, @unchecked Sendable {  // Immutable.
        let digest: Int
        let length: Int
        let linkingFiles: Bool

        init(digest: Int, length: Int, linkingFiles: Bool) {
            self.digest = digest
            self.length = length
            self.linkingFiles = linkingFiles
        }

        convenience init(_ text: String, linkingFiles: Bool) {
            var hasher = Hasher()
            let hashed: Void? = text.utf8.withContiguousStorageIfAvailable { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
            if hashed == nil { hasher.combine(text) }
            hasher.combine(linkingFiles)
            self.init(digest: hasher.finalize(), length: text.utf8.count, linkingFiles: linkingFiles)
        }

        override var hash: Int { digest }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return digest == other.digest && length == other.length && linkingFiles == other.linkingFiles
        }
    }

    private final class Box: Sendable {
        let text: String
        let blocks: [AgentMarkdownBlock]
        init(_ text: String, _ blocks: [AgentMarkdownBlock]) {
            self.text = text
            self.blocks = blocks
        }
    }

    private let cache = NSCache<Key, Box>()
    private let counts = Mutex((parses: 0, onMain: 0))

    private let style: AgentMarkdown.Style

    init(countLimit: Int, totalCostLimit: Int = 0, style: AgentMarkdown.Style = .prose) {
        self.style = style
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    /// How many texts this cache has parsed (misses).
    var parses: Int { counts.withLock { $0.parses } }
    /// How many of those parsed on the main thread (only a host that parses on a miss does, `markdownParsesOnMiss`).
    var mainThreadParses: Int { counts.withLock { $0.onMain } }

    /// `text`'s blocks if parsed; never parses.
    func cached(_ text: String, linkingFiles: Bool) -> [AgentMarkdownBlock]? {
        cached(text, key: Key(text, linkingFiles: linkingFiles))
    }

    func cached(_ text: String, key: Key) -> [AgentMarkdownBlock]? {
        guard let box = cache.object(forKey: key), box.text == text else { return nil }
        return box.blocks
    }

    /// Parses `text` and caches its blocks; `linkingFiles`: its file links and images rewritten first
    /// (`TranscriptFileLinks.rewrite`). Off the main thread (`MarkdownParses.request`, `MarkdownPrewarm`, the transcript
    /// layout builder) except in a host that parses on a miss (`markdownParsesOnMiss`).
    func parse(_ text: String, linkingFiles: Bool) -> [AgentMarkdownBlock] {
        let onMain = Thread.isMainThread
        let signpost = Perf.transcript.beginInterval(Perf.Name.markdownParse, id: Perf.transcript.makeSignpostID(),
                                                      "\(onMain ? "main" : "background")")
        let blocks = linkingFiles
            ? AgentMarkdown.parse(TranscriptFileLinks.rewrite(text), imageScheme: TranscriptFileLinks.scheme, style: style)
            : AgentMarkdown.parse(text, imageScheme: nil, style: style)
        Perf.transcript.endInterval(Perf.Name.markdownParse, signpost)
        counts.withLock {
            $0.parses += 1
            if onMain { $0.onMain += 1 }
        }
        store(blocks, text: text, key: Key(text, linkingFiles: linkingFiles))
        return blocks
    }

    func store(_ blocks: [AgentMarkdownBlock], text: String, key: Key) {
        cache.setObject(Box(text, blocks), forKey: key, cost: text.utf8.count * Self.costPerByte)
    }

    /// Drops every entry, as memory pressure may (tests).
    func removeAll() { cache.removeAllObjects() }
}
