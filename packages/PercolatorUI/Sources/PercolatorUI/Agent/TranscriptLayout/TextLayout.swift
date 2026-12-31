import CoreText
import Foundation

/// A typeset piece of text (ADR 0014): lines broken by `CTTypesetter` at a width, every line starting at `x` (a wrapped
/// line sits exactly under the first: hanging indents need no fixed-width marker), placed top-down in flipped
/// coordinates (y grows down, a line's `origin.y` is its baseline). Built off main; immutable, so shared freely
/// (CTLine is immutable and thread-safe).
final class TextLayout: @unchecked Sendable {
    struct Run: Sendable {
        /// UTF-16 range in the layout's string.
        let range: NSRange
        let role: TextRole
    }

    struct Line: @unchecked Sendable {
        let line: CTLine
        /// Baseline start, in the layout's coordinates.
        let origin: CGPoint
        /// UTF-16 range in the layout's string, its newline included.
        let range: NSRange
        let ascent: Double
        let descent: Double
        let leading: Double
        /// Typographic width (trailing whitespace included).
        let width: Double
        /// Runs in order with their role, for the cell to colour.
        let runs: [Run]
        /// Where the CTLine's own index 0 sits in the layout's string: a cut last line is typeset from its own string.
        let stringOffset: Int

        var top: Double { origin.y - ascent }
        var bottom: Double { origin.y + descent + leading }
    }

    struct Link: Equatable, Sendable {
        let rect: CGRect
        let url: URL
        let range: NSRange
    }

    /// A line through a strikethrough run, drawn in its run's role colour.
    struct Strike: Equatable, Sendable {
        let rect: CGRect
        let role: TextRole
    }

    let string: NSAttributedString
    let lines: [Line]
    /// One per strikethrough run, at half the run font's x-height, its underline thickness.
    let strikes: [Strike]
    /// Inline code chips: one per span per line, padded `ChipRects.verticalPadding` above and below.
    let chips: [CGRect]
    /// Prompt attachment tokens (`[Image #n]` drawn as `Image #n`, `PromptTokenRuns`): one wash per token per line,
    /// unpadded (a SwiftUI run background).
    let tokens: [CGRect]
    let links: [Link]
    /// Top of the first line to the bottom of the last (descent and leading included): what the text draws over.
    let height: Double

    var length: Int { string.length }

    /// `string` typeset in `width` points from `x`, `lineSpacing` points between lines (none after the last). At most
    /// `maxLines` lines (SwiftUI's `lineLimit`): the last one shown takes the rest of its paragraph, truncated per
    /// `truncation` with an ellipsis, and ends with one whenever text is cut. `alignment` places each line in `width`
    /// by its ink (trailing whitespace out): 0 leading, 0.5 centred, 1 trailing (a table column's).
    /// `window`/`windowMargin`: see `Window` (tests shrink them).
    init(_ string: NSAttributedString, x: Double, width: Double, lineSpacing: Double, maxLines: Int = .max,
         truncation: CTLineTruncationType = .end, alignment: Double = 0, window windowLength: Int = Window.length,
         windowMargin: Int = Window.margin) {
        self.string = string
        var lines: [Line] = []
        var chips: [CGRect] = []
        var tokens: [CGRect] = []
        var links: [Link] = []
        var strikes: [Strike] = []
        let text = string.string as NSString
        var window = Window(string, from: 0, length: windowLength)
        var start = 0
        var top = 0.0
        while start < string.length, lines.count < maxLines {
            var count = window.suggestLineBreak(at: start, width: width)
            // A line running into the window's last `windowMargin` units may go on past it: a new window from the
            // line's start, wider while the line still runs into its margin.
            while !window.reachesEnd, start + count > window.end - windowMargin {
                window = Window(string, from: start, length: max(windowLength, 2 * (count + windowMargin)))
                count = window.suggestLineBreak(at: start, width: width)
            }
            count = Self.keepingChipPadding(text, start: start, count: count)
            count = Self.keepingCommand(string, start: start, count: count)
            var ctLine = CTTypesetterCreateLine(window.typesetter, CFRange(location: start - window.base, length: count))
            // A line's run ranges start at its typesetter's base; a truncated line is typeset from its own string.
            var runBase = window.base
            if lines.count == maxLines - 1, start + count < string.length {
                ctLine = Self.truncatedLine(string, from: start, width: width, truncation: truncation)
                runBase = start
                count = string.length - start
            }
            let range = NSRange(location: start, length: count)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let lineWidth = CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
            if !lines.isEmpty { top += lineSpacing }
            let ink = Self.inkWidth(ctLine, width: lineWidth, string: string, range: NSRange(location: start, length: count),
                                    base: runBase)
            let origin = CGPoint(x: x + (alignment > 0 ? max(width - ink, 0) * alignment : 0), y: top + ascent)
            var runs: [Run] = []
            var chipRuns: [(CGRect, Bool)] = []
            var tokenRuns: [(CGRect, Bool)] = []
            // Links merge only within a line (a wrapped link is one per line), whatever fonts its runs use.
            let lineLinks = links.count
            for ctRun in CTLineGetGlyphRuns(ctLine) as? [CTRun] ?? [] {
                let cfRange = CTRunGetStringRange(ctRun)
                let runRange = NSRange(location: runBase + cfRange.location, length: cfRange.length)
                let attributes = CTRunGetAttributes(ctRun) as NSDictionary
                let role = (attributes[NSAttributedString.Key.transcriptRole] as? Int).flatMap(TextRole.init) ?? .primary
                runs.append(Run(range: runRange, role: role))
                let rect = Self.rect(of: ctRun, range: cfRange, in: ctLine, origin: origin)
                chipRuns.append((rect, attributes[NSAttributedString.Key.transcriptChip] as? Bool == true))
                tokenRuns.append((rect, attributes[NSAttributedString.Key.transcriptToken] as? Bool == true))
                if attributes[NSAttributedString.Key.transcriptStrike] as? Bool == true {
                    strikes.append(Self.strike(over: rect, run: ctRun, attributes: attributes, baseline: origin.y, role: role))
                }
                if let url = attributes[NSAttributedString.Key.transcriptLink] as? URL {
                    if links.count > lineLinks, let last = links.last, last.url == url,
                       NSMaxRange(last.range) == runRange.location {
                        links[links.count - 1] = Link(rect: last.rect.union(rect), url: url,
                                                      range: NSUnionRange(last.range, runRange))
                    } else {
                        links.append(Link(rect: rect, url: url, range: runRange))
                    }
                }
            }
            chips += ChipRects.merge(chipRuns)
            tokens += ChipRects.merge(tokenRuns).map { $0.insetBy(dx: 0, dy: ChipRects.verticalPadding) }
            lines.append(Line(line: ctLine, origin: origin, range: range, ascent: ascent, descent: descent, leading: leading,
                              width: lineWidth, runs: runs, stringOffset: runBase))
            top = origin.y + descent + leading
            start += count
        }
        self.lines = lines
        self.chips = chips
        self.tokens = tokens
        self.links = links
        self.strikes = strikes
        height = lines.last?.bottom ?? 0
    }

    /// The typesetter lines are broken with (#763): the whole string when it is at most `length` UTF-16 units, else the
    /// `length` units from a line start. CoreText's line break search over text without a break opportunity scans to
    /// the paragraph's end, so one typesetter over an unbroken 1 MB run made layout quadratic (~40 s); windows keep
    /// each search within `length`. A line is only taken while it ends before the window's last `margin` units (a
    /// break near the cut may move once the text goes on), so lines match the whole string's (a window starting inside
    /// a right-to-left paragraph takes its base direction from its own first strong character).
    struct Window {
        static let length = 16_384
        static let margin = 1_024

        let typesetter: CTTypesetter
        /// The window's first UTF-16 index in the string.
        let base: Int
        let end: Int
        let reachesEnd: Bool

        init(_ string: NSAttributedString, from start: Int, length: Int) {
            guard start > 0 || string.length > length else {
                typesetter = CTTypesetterCreateWithAttributedString(string)
                (base, end, reachesEnd) = (0, string.length, true)
                return
            }
            var end = min(start + max(length, 1), string.length)
            if end < string.length {
                // Never cut a composed character (surrogate pair, combining marks).
                let composed = (string.string as NSString).rangeOfComposedCharacterSequence(at: end)
                if composed.location > start { end = composed.location }
            }
            typesetter = CTTypesetterCreateWithAttributedString(
                string.attributedSubstring(from: NSRange(location: start, length: end - start)))
            (base, self.end, reachesEnd) = (start, end, end == string.length)
        }

        /// The UTF-16 length of the line starting at `start` (a string index), at least 1.
        func suggestLineBreak(at start: Int, width: Double) -> Int {
            max(CTTypesetterSuggestLineBreak(typesetter, start - base, max(width, 1)), 1)
        }
    }

    /// `count` unless it ends the line on a chip's opening pad (`AgentMarkdown.chipPad`) with the code on the next:
    /// CoreText hangs trailing whitespace past the width and counts the no-break pad as whitespace, so it breaks
    /// there when the pad lands on the edge. Then the line ends before the pad and the chip wraps whole.
    static func keepingChipPadding(_ text: NSString, start: Int, count: Int) -> Int {
        let end = start + count
        // The line breaks right before a chip's closing pad (it follows code, not a space): the pad hangs past the
        // width like trailing whitespace, never alone on the next line.
        if end < text.length, text.character(at: end) == chipPadUnit, end > start, !Self.isBreakSpace(text.character(at: end - 1)),
           text.character(at: end - 1) != chipPadUnit {
            return count + 1
        }
        guard end < text.length, count > 1, text.character(at: end - 1) == chipPadUnit else { return count }
        let next = text.character(at: end)
        return next == 0x20 || next == 0x0A ? count : count - 1
    }

    /// `count` unless it ends the line inside a prompt's `/command` (CoreText breaks after a `/`): then the command wraps
    /// whole. One wider than the line breaks where it must.
    private static func keepingCommand(_ string: NSAttributedString, start: Int, count: Int) -> Int {
        let end = start + count
        var command = NSRange()
        guard end < string.length, string.attribute(.transcriptCommand, at: end, effectiveRange: &command) != nil,
              command.location > start, command.location < end else { return count }
        return command.location - start
    }

    private static func isBreakSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x0A }

    private static let chipPadUnit = AgentMarkdown.chipPad.utf16.first ?? 0x202F

    /// The last line shown when text is cut: the rest of `start`'s paragraph, an ellipsis after it when later paragraphs
    /// are cut, truncated to `width` (the ellipsis in the attributes of the text it follows).
    private static func truncatedLine(_ string: NSAttributedString, from start: Int, width: Double,
                                      truncation: CTLineTruncationType) -> CTLine {
        let text = string.string as NSString
        let newline = text.range(of: "\n", range: NSRange(location: start, length: string.length - start)).location
        let end = newline == NSNotFound ? string.length : newline
        let rest = NSMutableAttributedString(attributedString: string.attributedSubstring(
            from: NSRange(location: start, length: end - start)))
        let attributes = string.attributes(at: max(min(end, string.length) - 1, start), effectiveRange: nil)
        let ellipsis = NSAttributedString(string: "\u{2026}", attributes: attributes)
        if end < string.length { rest.append(ellipsis) }
        let full = CTLineCreateWithAttributedString(rest)
        return CTLineCreateTruncatedLine(full, max(width, 1), truncation, CTLineCreateWithAttributedString(ellipsis)) ?? full
    }

    private static func strike(over rect: CGRect, run: CTRun, attributes: NSDictionary, baseline: Double,
                               role: TextRole) -> Strike {
        // The run's own font: CoreText gives every run one (a fallback run the font it drew with).
        let font = attributes[kCTFontAttributeName as String] as! CTFont  // swiftlint:disable:this force_cast
        let thickness = max(CTFontGetUnderlineThickness(font), 1)
        let y = baseline - CTFontGetXHeight(font) / 2 - thickness / 2
        return Strike(rect: CGRect(x: rect.minX, y: y, width: rect.width, height: thickness), role: role)
    }

    /// A run's typographic box: its x span on the line, its own ascent and descent about the baseline.
    private static func rect(of run: CTRun, range: CFRange, in line: CTLine, origin: CGPoint) -> CGRect {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        _ = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
        let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
        let end = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
        return CGRect(x: origin.x + min(start, end), y: origin.y - ascent, width: abs(end - start), height: ascent + descent)
    }

    /// A line's width without its trailing whitespace, except a chip's closing narrow no-break space (`AgentMarkdown.chipPad`):
    /// the chip draws over it.
    private static func inkWidth(_ line: CTLine, width: Double, string: NSAttributedString, range: NSRange,
                                 base: Int) -> Double {
        let trailing = CTLineGetTrailingWhitespaceWidth(line)
        guard trailing > 0 else { return width }
        let text = string.string as NSString
        var end = NSMaxRange(range)
        while end > range.location, text.character(at: end - 1) == 0x0A { end -= 1 }
        guard end > range.location, text.character(at: end - 1) == 0x202F else { return width - trailing }
        // Up to the chip's closing narrow no-break space, without the line's break.
        return CTLineGetOffsetForStringIndex(line, end - base, nil)
    }

    /// The link under `point`, if any.
    func link(at point: CGPoint) -> URL? { links.first { $0.rect.contains(point) }?.url }

    /// The UTF-16 caret index nearest `point`: above the text = 0, below = the end, else on the line whose band holds
    /// it (the nearer line in the spacing between two), never past a line's hard break.
    func index(at point: CGPoint) -> Int {
        guard let first = lines.first, let last = lines.last else { return 0 }
        if point.y < first.top { return 0 }
        if point.y >= last.bottom { return length }
        let next = lines.firstIndex { point.y < $0.bottom } ?? lines.count - 1
        var line = lines[next]
        if next > 0, point.y < line.top, point.y - lines[next - 1].bottom < line.top - point.y { line = lines[next - 1] }
        var end = NSMaxRange(line.range)
        if end > line.range.location, (string.string as NSString).character(at: end - 1) == 0x0A { end -= 1 }
        let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - line.origin.x, y: 0))
        guard index != kCFNotFound else { return line.range.location }
        return min(max(index + line.stringOffset, line.range.location), end)
    }

    /// Highlight rects for `range`: one per line it touches, each the line's full band.
    func rects(for range: NSRange) -> [CGRect] {
        guard range.length > 0 else { return [] }
        return lines.compactMap { line in
            let start = max(range.location, line.range.location)
            let end = min(NSMaxRange(range), NSMaxRange(line.range))
            guard start < end else { return nil }
            let x0 = CTLineGetOffsetForStringIndex(line.line, start - line.stringOffset, nil)
            let x1 = CTLineGetOffsetForStringIndex(line.line, end - line.stringOffset, nil)
            return CGRect(x: line.origin.x + min(x0, x1), y: line.top, width: abs(x1 - x0), height: line.bottom - line.top)
        }
    }
}
