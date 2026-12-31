import Foundation

/// The Markdown the composer shows while the person types (#129): styles over the field's display text, never a change to
/// it (the sent text is exactly what was typed; delimiters stay visible, dimmed as `.syntax`). A light CommonMark subset,
/// one line at a time: fenced code (an unclosed fence runs to the end), `>` quotes, `#` headings, list markers, then inline
/// code spans, `*`/`_` emphasis and strong (`_` only at word boundaries), `~~` strikethrough, backslash escapes. Inline
/// spans never cross a line break. Chips (U+FFFC) are never styled. Offsets are UTF-16 (the text views' storage).
enum ComposerMarkdownStyle {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let strong = Style(rawValue: 1 << 0)
        static let emphasis = Style(rawValue: 1 << 1)
        static let code = Style(rawValue: 1 << 2)
        static let strike = Style(rawValue: 1 << 3)
        static let heading = Style(rawValue: 1 << 4)
        static let quote = Style(rawValue: 1 << 5)
        static let listMarker = Style(rawValue: 1 << 6)
        /// A delimiter or marker character itself (drawn dimmed).
        static let syntax = Style(rawValue: 1 << 7)
    }

    /// A maximal stretch of one non-empty style, in UTF-16 offsets; runs are ascending and disjoint.
    struct Run: Equatable, Sendable {
        var range: Range<Int>
        var style: Style
    }

    /// A quote line or list item outside code (the field indents it): `range` = the line with its break, `contentStart`
    /// = where its text starts after the `>` prefix and the list marker (a wrapped line hangs there).
    struct Paragraph: Equatable, Sendable {
        var range: Range<Int>
        var quoteDepth: Int
        var listItem: Bool
        var contentStart: Int
    }

    /// A fenced code block: `range` = its lines, fences and breaks included; `content` = the code lines between them, with
    /// their breaks; `language` = the info string's first word.
    struct CodeBlock: Equatable, Sendable {
        var range: Range<Int>
        var content: Range<Int>
        var language: String?
    }

    struct Scan: Sendable {
        var runs: [Run] = []
        var paragraphs: [Paragraph] = []
        /// Inline code spans, backticks included (what the field draws a chip behind); never fenced code.
        var codeSpans: [Range<Int>] = []
        var codeBlocks: [CodeBlock] = []

        /// Where no command is read (`CommandMention.all`).
        var code: [Range<Int>] { codeSpans + codeBlocks.map(\.range) }
    }

    static func runs(in text: String) -> [Run] { scan(text).runs }

    static func paragraphs(in text: String) -> [Paragraph] { scan(text).paragraphs }

    static func scan(_ text: String) -> Scan {
        let units = Array(text.utf16)
        var styles = [Style](repeating: [], count: units.count)
        var scan = Scan()
        var fence: Fence?
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count, units[end] != lineFeed, units[end] != carriageReturn { end += 1 }
            var next = end
            if next < units.count { next += units[next] == carriageReturn && next + 1 < units.count && units[next + 1] == lineFeed ? 2 : 1 }
            styleLine(start..<end, through: next, units, &styles, fence: &fence, into: &scan)
            start = next
        }
        for index in units.indices where units[index] == chip { styles[index] = [] }
        for index in units.indices where !styles[index].isEmpty {
            if let last = scan.runs.last, last.range.upperBound == index, last.style == styles[index] {
                scan.runs[scan.runs.count - 1].range = last.range.lowerBound..<index + 1
            } else {
                scan.runs.append(Run(range: index..<index + 1, style: styles[index]))
            }
        }
        return scan
    }

    // MARK: Blocks

    private struct Fence {
        let unit: UInt16
        let length: Int
    }

    /// `line` excludes its break; `through` is where the next line starts (code blocks style their breaks too). `scan` gets the
    /// line's paragraph when it is a quote or list item, its code spans and the code block it opens, extends or closes.
    private static func styleLine(_ line: Range<Int>, through next: Int, _ units: [UInt16], _ styles: inout [Style], fence: inout Fence?,
                                  into scan: inout Scan) {
        let end = line.upperBound
        var index = skipIndent(from: line.lowerBound, to: end, units)
        if let open = fence {
            let length = runLength(of: open.unit, from: index, to: end, units)
            if length >= open.length, units[(index + length)..<end].allSatisfy(isWhitespace) {
                add(.code, line.lowerBound..<end, &styles)
                add(.syntax, index..<index + length, &styles)
                fence = nil
            } else {
                add(.code, line.lowerBound..<next, &styles)
                scan.codeBlocks[scan.codeBlocks.count - 1].content = scan.codeBlocks[scan.codeBlocks.count - 1].content.lowerBound..<next
            }
            scan.codeBlocks[scan.codeBlocks.count - 1].range = scan.codeBlocks[scan.codeBlocks.count - 1].range.lowerBound..<next
            return
        }
        if index < end, units[index] == backtick || units[index] == tilde {
            let unit = units[index]
            let length = runLength(of: unit, from: index, to: end, units)
            if length >= 3, unit == tilde || !units[(index + length)..<end].contains(backtick) {
                fence = Fence(unit: unit, length: length)
                add(.code, line.lowerBound..<next, &styles)
                add(.syntax, index..<index + length, &styles)
                let language = units[(index + length)..<end].split(whereSeparator: isWhitespace).first
                scan.codeBlocks.append(CodeBlock(range: line.lowerBound..<next, content: next..<next,
                                                 language: language.map { String(decoding: $0, as: UTF16.self) }))
                return
            }
        }
        var lineStyle: Style = []
        var styledFrom = index
        var quoteDepth = 0
        while index < end, units[index] == greaterThan {
            styles[index].formUnion([.quote, .syntax])
            lineStyle.insert(.quote)
            quoteDepth += 1
            index += 1
            styledFrom = index
            index = skipIndent(from: index, to: end, units)
        }
        var paragraph = quoteDepth > 0 ? Paragraph(range: line.lowerBound..<next, quoteDepth: quoteDepth, listItem: false, contentStart: index) : nil
        // A nested item sits at any indent (its parent's content column).
        var markerAt = index
        while markerAt < end, units[markerAt] == space { markerAt += 1 }
        let hashes = runLength(of: hash, from: index, to: end, units)
        if (1...6).contains(hashes), index + hashes == end || isWhitespace(units[index + hashes]) {
            add([.heading, .syntax], index..<index + hashes, &styles)
            lineStyle.insert(.heading)
            index += hashes
            styledFrom = index
        } else if let marker = listMarkerLength(at: markerAt, to: end, units) {
            add(.listMarker, markerAt..<markerAt + marker, &styles)
            index = markerAt + marker
            paragraph = Paragraph(range: line.lowerBound..<next, quoteDepth: quoteDepth, listItem: true, contentStart: index + 1)
        }
        if !lineStyle.isEmpty { add(lineStyle, styledFrom..<end, &styles) }
        styleInline(index..<end, units, &styles, codeSpans: &scan.codeSpans)
        if let paragraph { scan.paragraphs.append(paragraph) }
    }

    /// `-`/`*`/`+` or 1-9 digits then `.`/`)`, followed by whitespace or the line end.
    private static func listMarkerLength(at index: Int, to end: Int, _ units: [UInt16]) -> Int? {
        guard index < end else { return nil }
        var length: Int
        if units[index] == hyphen || units[index] == asterisk || units[index] == plus {
            length = 1
        } else {
            var digits = 0
            while index + digits < end, digits < 10, isDigit(units[index + digits]) { digits += 1 }
            guard (1...9).contains(digits), index + digits < end, units[index + digits] == period || units[index + digits] == closeParen else {
                return nil
            }
            length = digits + 1
        }
        guard index + length < end, isWhitespace(units[index + length]) else { return nil }
        return length
    }

    // MARK: Inline

    private struct Delimiter {
        let unit: UInt16
        let start: Int
        /// The whole run's, and whether it could also close (CommonMark's rule of three).
        let length: Int
        let canClose: Bool
        /// Unmatched characters, the run's first ones (matches take the innermost, the run's end).
        var remaining: Int
    }

    private static func styleInline(_ range: Range<Int>, _ units: [UInt16], _ styles: inout [Style], codeSpans: inout [Range<Int>]) {
        var openers: [Delimiter] = []
        var index = range.lowerBound
        let end = range.upperBound
        while index < end {
            let unit = units[index]
            if unit == backslash, index + 1 < end, isASCIIPunctuation(units[index + 1]) {
                index += 2
                continue
            }
            if unit == backtick {
                let length = runLength(of: backtick, from: index, to: end, units)
                if let close = closingBackticks(length, from: index + length, to: end, units) {
                    add([.code, .syntax], index..<index + length, &styles)
                    add(.code, index + length..<close, &styles)
                    add([.code, .syntax], close..<close + length, &styles)
                    codeSpans.append(index..<close + length)
                    index = close + length
                } else {
                    index += length
                }
                continue
            }
            guard unit == asterisk || unit == underscore || unit == tilde else {
                index += 1
                continue
            }
            let length = runLength(of: unit, from: index, to: end, units)
            defer { index += length }
            if unit == tilde, length != 2 { continue }
            let before = index > range.lowerBound ? units[index - 1] : nil
            let after = index + length < end ? units[index + length] : nil
            let spaceBefore = before.map(isWhitespace) ?? true, spaceAfter = after.map(isWhitespace) ?? true
            let markBefore = before.map(isASCIIPunctuation) ?? false, markAfter = after.map(isASCIIPunctuation) ?? false
            let leftFlanking = !spaceAfter && (!markAfter || spaceBefore || markBefore)
            let rightFlanking = !spaceBefore && (!markBefore || spaceAfter || markAfter)
            var canOpen = leftFlanking
            var canClose = rightFlanking
            if unit == underscore {
                canOpen = leftFlanking && !(before.map(isWordCharacter) ?? false)
                canClose = rightFlanking && !(after.map(isWordCharacter) ?? false)
            }
            // A glob's stars (`src/*/a`, `*.swift`) are text: the sent bubble drops delimiters, which would change the path.
            if unit == asterisk {
                if before == slash { continue }
                if length == 1, after == period { canOpen = false }
            }
            var remaining = length
            var closeStart = index
            if canClose {
                var opener = openers.count - 1
                while opener >= 0, remaining > 0 {
                    let sum = openers[opener].length + length
                    let isTorn = unit != tilde && (openers[opener].canClose || canOpen) && sum.isMultiple(of: 3) && !length.isMultiple(of: 3)
                    guard openers[opener].unit == unit, !isTorn else {
                        opener -= 1
                        continue
                    }
                    let used = unit == tilde ? 2 : (remaining >= 2 && openers[opener].remaining >= 2 ? 2 : 1)
                    let style: Style = unit == tilde ? .strike : (used == 2 ? .strong : .emphasis)
                    let openEnd = openers[opener].start + openers[opener].remaining
                    add(style, openEnd - used..<closeStart + used, &styles)
                    add(.syntax, openEnd - used..<openEnd, &styles)
                    add(.syntax, closeStart..<closeStart + used, &styles)
                    remaining -= used
                    closeStart += used
                    openers[opener].remaining -= used
                    openers.removeSubrange((opener + 1)...)
                    if openers[opener].remaining == 0 {
                        openers.removeLast()
                        opener -= 1
                    }
                }
            }
            if remaining > 0, canOpen { openers.append(Delimiter(unit: unit, start: closeStart, length: length, canClose: canClose, remaining: remaining)) }
        }
    }

    /// The start of the next run of exactly `length` backticks.
    private static func closingBackticks(_ length: Int, from start: Int, to end: Int, _ units: [UInt16]) -> Int? {
        var index = start
        while index < end {
            guard units[index] == backtick else {
                index += 1
                continue
            }
            let run = runLength(of: backtick, from: index, to: end, units)
            if run == length { return index }
            index += run
        }
        return nil
    }

    // MARK: Characters

    private static func add(_ style: Style, _ range: Range<Int>, _ styles: inout [Style]) {
        for index in range { styles[index].formUnion(style) }
    }

    private static func runLength(of unit: UInt16, from start: Int, to end: Int, _ units: [UInt16]) -> Int {
        var index = start
        while index < end, units[index] == unit { index += 1 }
        return index - start
    }

    /// Up to three spaces (four would be indented code, which the composer doesn't style).
    private static func skipIndent(from start: Int, to end: Int, _ units: [UInt16]) -> Int {
        var index = start
        while index < end, index - start < 3, units[index] == space { index += 1 }
        return index
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool { unit == space || unit == tab }
    private static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }
    private static func isASCIIPunctuation(_ unit: UInt16) -> Bool {
        (0x21...0x2F).contains(unit) || (0x3A...0x40).contains(unit) || (0x5B...0x60).contains(unit) || (0x7B...0x7E).contains(unit)
    }

    /// Letters, digits and anything non-ASCII (an intraword `_` never delimits: `snake_case`).
    private static func isWordCharacter(_ unit: UInt16) -> Bool { !isWhitespace(unit) && !isASCIIPunctuation(unit) }

    private static let lineFeed: UInt16 = 0x0A
    private static let carriageReturn: UInt16 = 0x0D
    private static let space: UInt16 = 0x20
    private static let tab: UInt16 = 0x09
    private static let backtick: UInt16 = 0x60
    private static let tilde: UInt16 = 0x7E
    private static let asterisk: UInt16 = 0x2A
    private static let underscore: UInt16 = 0x5F
    private static let backslash: UInt16 = 0x5C
    private static let greaterThan: UInt16 = 0x3E
    private static let hash: UInt16 = 0x23
    private static let hyphen: UInt16 = 0x2D
    private static let plus: UInt16 = 0x2B
    private static let slash: UInt16 = 0x2F
    private static let period: UInt16 = 0x2E
    private static let closeParen: UInt16 = 0x29
    private static let chip: UInt16 = 0xFFFC
}
