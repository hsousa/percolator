import Foundation
import PercolatorProtocol

/// A sent prompt's text as its bubble draws it (#1712): what the composer styled while it was typed
/// (`ComposerMarkdownStyle`, the same scan, never the replies' Markdown parser), its delimiters gone. What the composer
/// doesn't style (tables, links, HTML, indentation, blank lines, backslashes) stays as typed. Pure; shared by the drawn
/// bubble (`PromptMarkdownLayout`) and `PromptBlock`.
enum PromptMarkdown {
    /// A stretch drawn one way.
    struct Span: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case text
            /// Inline code, without its backticks.
            case code
            /// An attachment token's chip label (`PromptTokenRuns`).
            case token
            /// A `/command` candidate (`CommandMention`).
            case command(CommandMark)
        }

        var text: String
        /// `strong`, `emphasis`, `strike` and `heading` only.
        var style: ComposerMarkdownStyle.Style = []
        var kind = Kind.text
    }

    /// Lines drawn as one text, without the break after them.
    struct Block: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case text
            /// A list item: `•` or its number as typed, and the spaces before it.
            case item(marker: String, indent: Int)
            /// A fenced block's code.
            case code(language: String?)
        }

        var kind = Kind.text
        /// How many `>` it sits under.
        var quoteDepth = 0
        var spans: [Span]

        var text: String { spans.map(\.text).joined() }
    }

    /// A longer prompt (UTF-16) stays as typed, tokens aside: a pasted log makes thousands of blocks.
    static let maxLength = 100_000

    static func blocks(text: String, attachments: [PromptAttachment]? = nil) -> [Block] {
        let segments = PromptTokenRuns.segments(text: text, attachments: attachments) ?? [.text(text)]
        guard text.utf16.count <= maxLength else {
            return [Block(spans: segments.map { segment in
                switch segment {
                case .text(let plain): Span(text: plain)
                case .token(let label): Span(text: label, kind: .token)
                }
            })]
        }
        return Builder(segments).blocks()
    }

    private struct Builder {
        private typealias Style = ComposerMarkdownStyle.Style

        private let units: [UInt16]
        private let styles: [Style]
        private let scan: ComposerMarkdownStyle.Scan
        /// Chip labels by the offset of the U+FFFC standing for them while scanning, as in the composer's field.
        private let labels: [Int: String]
        /// Mentions by where they start.
        private let mentions: [Int: CommandMention]
        private let inlineCode: Set<Int>

        init(_ segments: [PromptTokenRuns.Segment]) {
            var source = ""
            var offset = 0
            var labels: [Int: String] = [:]
            for segment in segments {
                switch segment {
                case .text(let plain):
                    source += plain
                    offset += plain.utf16.count
                case .token(let label):
                    labels[offset] = label
                    source += "\u{FFFC}"
                    offset += 1
                }
            }
            let scan = ComposerMarkdownStyle.scan(source)
            let units = Array(source.utf16)
            var styles = [Style](repeating: [], count: offset)
            for run in scan.runs {
                for index in run.range { styles[index] = run.style }
            }
            for span in scan.codeSpans { Self.dropPadding(of: span, units, &styles) }
            self.units = units
            self.styles = styles
            self.scan = scan
            self.labels = labels
            mentions = Dictionary(CommandMention.all(in: source, outside: scan.code).map { ($0.range.lowerBound, $0) },
                                  uniquingKeysWith: { first, _ in first })
            inlineCode = Set(scan.codeSpans.flatMap { $0 })
        }

        /// A code span with a space at both ends (`` `` `a` `` ``) draws without them, unless it is all spaces.
        private static func dropPadding(of span: Range<Int>, _ units: [UInt16], _ styles: inout [Style]) {
            var start = span.lowerBound, end = span.upperBound - 1
            while start < end, units[start] == units[span.lowerBound] { start += 1 }
            while end > start, units[end] == units[span.lowerBound] { end -= 1 }
            guard end > start, units[start] == space, units[end] == space, units[start...end].contains(where: { $0 != space }) else { return }
            styles[start].insert(.syntax)
            styles[end].insert(.syntax)
        }

        func blocks() -> [Block] {
            var blocks: [Block] = []
            var cursor = 0
            var paragraphs = scan.paragraphs[...], codeBlocks = scan.codeBlocks[...]
            /// The lines up to `end`, as typed: their last break only separates them from the block after.
            func text(to end: Int) {
                if cursor < end { blocks.append(Block(spans: spans(cursor..<(end == units.count ? end : withoutBreak(cursor..<end))))) }
            }
            while paragraphs.first != nil || codeBlocks.first != nil {
                let paragraphStart = paragraphs.first?.range.lowerBound ?? .max
                if let code = codeBlocks.first, code.range.lowerBound < paragraphStart {
                    codeBlocks.removeFirst()
                    text(to: code.range.lowerBound)
                    let content = code.content.lowerBound..<withoutBreak(code.content)
                    blocks.append(Block(kind: .code(language: code.language), spans: [Span(text: plain(content))]))
                    cursor = code.range.upperBound
                } else if let paragraph = paragraphs.popFirst() {
                    text(to: paragraph.range.lowerBound)
                    if paragraph.listItem {
                        blocks.append(item(paragraph))
                    } else {
                        var quoted = spans(paragraph.contentStart..<withoutBreak(paragraph.range))
                        var end = paragraph.range.upperBound
                        while let next = paragraphs.first, next.range.lowerBound == end, !next.listItem, next.quoteDepth == paragraph.quoteDepth {
                            paragraphs.removeFirst()
                            append(Span(text: "\n"), to: &quoted)
                            spans(next.contentStart..<withoutBreak(next.range)).forEach { append($0, to: &quoted) }
                            end = next.range.upperBound
                        }
                        blocks.append(Block(quoteDepth: paragraph.quoteDepth, spans: quoted))
                        cursor = end
                        continue
                    }
                    cursor = paragraph.range.upperBound
                }
            }
            text(to: units.count)
            return blocks
        }

        private func item(_ paragraph: ComposerMarkdownStyle.Paragraph) -> Block {
            let end = withoutBreak(paragraph.range)
            let markerEnd = paragraph.contentStart - 1
            let markerStart = paragraph.range.first { styles[$0].contains(.listMarker) } ?? markerEnd
            var indent = 0
            while markerStart - indent > paragraph.range.lowerBound, units[markerStart - indent - 1] == Self.space { indent += 1 }
            // A quote's `> ` has a space of its own.
            if paragraph.quoteDepth > 0 { indent = max(indent - 1, 0) }
            var start = min(paragraph.contentStart, end)
            while start < end, Self.isBlank(units[start]) { start += 1 }
            let marker = String(decoding: units[markerStart..<markerEnd], as: UTF16.self)
            return Block(kind: .item(marker: marker.count == 1 ? "•" : marker, indent: indent), quoteDepth: paragraph.quoteDepth,
                         spans: spans(start..<end))
        }

        /// `range` as styled stretches, delimiters and heading marks left out.
        private func spans(_ range: Range<Int>) -> [Span] {
            var spans: [Span] = []
            var index = range.lowerBound
            while index < range.upperBound {
                if let label = labels[index] {
                    append(Span(text: label, kind: .token), to: &spans)
                    index += 1
                    continue
                }
                let style = styles[index]
                if style.contains(.syntax) {
                    index = units[index] == Self.hash ? heading(at: index, to: range.upperBound, &spans) : index + 1
                    continue
                }
                if let mention = mentions[index], mention.range.upperBound <= range.upperBound {
                    append(Span(text: string(mention.range), style: style.intersection(Self.drawn), kind: .command(mention.mark)), to: &spans)
                    index = mention.range.upperBound
                    continue
                }
                let isCode = inlineCode.contains(index)
                var end = index + 1
                while end < range.upperBound, styles[end] == style, labels[end] == nil, mentions[end] == nil, inlineCode.contains(end) == isCode {
                    end += 1
                }
                append(Span(text: string(index..<end), style: style.intersection(Self.drawn),
                            kind: isCode ? .code : .text), to: &spans)
                index = end
            }
            return spans
        }

        /// Past a heading's `#`s and the space after them; a heading with no words keeps them as typed.
        private func heading(at start: Int, to end: Int, _ spans: inout [Span]) -> Int {
            var index = start
            while index < end, units[index] == Self.hash { index += 1 }
            while index < end, Self.isBlank(units[index]) { index += 1 }
            guard index == end || Self.isBreak(units[index]) else { return index }
            append(Span(text: string(start..<index)), to: &spans)
            return index
        }

        private func append(_ span: Span, to spans: inout [Span]) {
            if span.kind == .text, let last = spans.last, last.kind == .text, last.style == span.style {
                spans[spans.count - 1].text += span.text
            } else {
                spans.append(span)
            }
        }

        private func string(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }

        /// `range` as typed, a token by its label.
        private func plain(_ range: Range<Int>) -> String {
            var text = "", start = range.lowerBound
            for index in range {
                guard let label = labels[index] else { continue }
                text += string(start..<index) + label
                start = index + 1
            }
            return text + string(start..<range.upperBound)
        }

        /// Where `range` ends before its last line break.
        private func withoutBreak(_ range: Range<Int>) -> Int {
            var end = range.upperBound
            guard end > range.lowerBound, Self.isBreak(units[end - 1]) else { return end }
            end -= 1
            if units[end] == Self.lineFeed, end > range.lowerBound, units[end - 1] == Self.carriageReturn { end -= 1 }
            return end
        }

        private static func isBlank(_ unit: UInt16) -> Bool { unit == space || unit == 0x09 }
        private static func isBreak(_ unit: UInt16) -> Bool { unit == lineFeed || unit == carriageReturn }

        private static let drawn: Style = [.strong, .emphasis, .strike, .heading]
        private static let space: UInt16 = 0x20
        private static let lineFeed: UInt16 = 0x0A
        private static let carriageReturn: UInt16 = 0x0D
        private static let hash: UInt16 = 0x23
    }
}
