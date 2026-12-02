import SwiftUI

/// A text preview as one `AttributedString` per line, coloured by spans computed once over the whole text (a block
/// comment keeps its colour across lines). Drawn row by row in a lazy stack, never as one giant `Text`; a line longer
/// than `maxLineLength` shows its start and "…" (one `Text` that wide would stall layout).
enum FilePreviewLines {
    /// UTF-16 units of a line drawn before it is cut with "…".
    static let maxLineLength = 10_000
    static let ellipsis = "…"

    /// One file's lines as drawn, tagged with what they were built from.
    struct Rendered: Equatable {
        let path: String
        let source: String
        /// The language asked for (canonical; nil = plain), whether or not any span came of it (#1172).
        let language: String?
        let lines: [AttributedString]
        /// The widest drawn line in monospaced columns.
        let columns: Int
        /// Some line was longer than `maxLineLength` ("Long lines are shortened.").
        let shortened: Bool
        let highlighted: Bool
    }

    /// `text` cut at `\n`, `\r\n` and a lone `\r` (no empty line after a final break); `spans` are UTF-16 offsets into
    /// `text`. Spans past a line's end (or its `maxLineLength` cut) are cut there; line breaks are never part of a line.
    static func lines(_ text: String, spans: [HighlightSpan]) -> [AttributedString] {
        let units = Array(text.utf16)
        let ranges = lineRanges(units)
        var buckets = Array(repeating: [HighlightSpan](), count: ranges.count)
        for span in spans where !span.range.isEmpty && span.range.lowerBound >= 0 {
            var line = Self.line(containing: span.range.lowerBound, in: ranges)
            while line < ranges.count, ranges[line].lowerBound < span.range.upperBound {
                let shown = shownRange(ranges[line], in: units)
                let lower = max(span.range.lowerBound, shown.lowerBound)
                let upper = min(span.range.upperBound, shown.upperBound)
                if lower < upper {
                    buckets[line].append(HighlightSpan(range: (lower - shown.lowerBound) ..< (upper - shown.lowerBound), kind: span.kind))
                }
                line += 1
            }
        }
        return ranges.indices.map { line in
            let shown = shownRange(ranges[line], in: units)
            var styled = HighlightedText.attributed(String(decoding: units[shown], as: UTF16.self), spans: buckets[line])
            if shown != ranges[line] { styled.append(AttributedString(ellipsis)) }
            return styled
        }
    }

    /// The widest drawn line in monospaced columns (`DiffPresentation.columns`, cut lines with their "…"), for the scroll
    /// content's width.
    static func widestLine(_ text: String) -> Int {
        let units = Array(text.utf16)
        return lineRanges(units).reduce(0) { widest, range in
            let shown = shownRange(range, in: units)
            let columns = DiffPresentation.columns(String(decoding: units[shown], as: UTF16.self)) + (shown == range ? 0 : 1)
            return max(widest, columns)
        }
    }

    /// Some line is longer than `maxLineLength`.
    static func isShortened(_ text: String) -> Bool {
        let units = Array(text.utf16)
        return lineRanges(units).contains { $0.count > maxLineLength }
    }

    /// The lines of `text` with `spans` (empty: plain) of `language`, measured.
    static func render(_ text: String, path: String, language: String? = nil, spans: [HighlightSpan]) -> Rendered {
        Rendered(
            path: path, source: text, language: language, lines: lines(text, spans: spans), columns: widestLine(text), shortened: isShortened(text),
            highlighted: !spans.isEmpty
        )
    }

    /// What to draw for `text` of `path`: lines built from it, else the same file's older lines (a quiet re-read keeps
    /// them until the new ones are ready); nil (a spinner) for another file.
    static func shown(_ rendered: Rendered?, path: String, text: String) -> Rendered? {
        guard let rendered, rendered.path == path else { return nil }
        return rendered
    }

    /// What to keep after a render finished: `new` only when it was built from the current `text` of `path` in the current
    /// `language`, its task wasn't cancelled, and it doesn't replace highlighted lines of the same text and language with
    /// plain ones (another language's colours go at once: Plain Text must drop them).
    static func accept(
        _ new: Rendered?, over current: Rendered?, path: String, language: String? = nil, text: String, cancelled: Bool
    ) -> Rendered? {
        guard let new, !cancelled, new.path == path, new.source == text, new.language == language else { return current }
        if let current, current.path == path, current.source == text, current.language == language, current.highlighted,
           !new.highlighted { return current }
        return new
    }

    /// The highlighted lines of a file at `path` in `language` (canonical, `PreviewLanguageMenu.resolve`), spans computed
    /// once over the whole text off the main actor; nil when it stays plain (no language, over
    /// `HighlightedText.maxHighlightedLength`, no spans, cancelled).
    static func highlighted(_ text: String, path: String, language: String?, highlighter: any CodeHighlighter) async -> Rendered? {
        guard let language, Languages.canonical(language) != nil, text.utf16.count <= HighlightedText.maxHighlightedLength
        else { return nil }
        let spans = await HighlightedText.spans(highlighter, code: text, language: language)
        guard !spans.isEmpty, !Task.isCancelled else { return nil }
        return await HighlightedText.cancellable { render(text, path: path, language: language, spans: spans) }
    }

    /// The plain lines (tagged with the `language` the highlighted ones will be in), built off the main actor; nil when
    /// cancelled.
    static func plain(_ text: String, path: String, language: String? = nil) async -> Rendered? {
        await HighlightedText.cancellable { render(text, path: path, language: language, spans: []) }
    }

    /// The part of a line that is drawn: all of it, or its first `maxLineLength` units (never half a surrogate pair).
    private static func shownRange(_ range: Range<Int>, in units: [UInt16]) -> Range<Int> {
        guard range.count > maxLineLength else { return range }
        var end = range.lowerBound + maxLineLength
        if UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        return range.lowerBound ..< end
    }

    /// Each line's UTF-16 range without its break, in order; at least one (an empty text is one empty line).
    private static func lineRanges(_ units: [UInt16]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var index = 0
        while index < units.count {
            switch units[index] {
            case 0x0A:
                ranges.append(start ..< index)
                index += 1
                start = index
            case 0x0D:
                ranges.append(start ..< index)
                index += index + 1 < units.count && units[index + 1] == 0x0A ? 2 : 1
                start = index
            default:
                index += 1
            }
        }
        if start < units.count || ranges.isEmpty { ranges.append(start ..< units.count) }
        return ranges
    }

    /// The last line starting at or before `offset`.
    private static func line(containing offset: Int, in ranges: [Range<Int>]) -> Int {
        var low = 0
        var high = ranges.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if ranges[middle].lowerBound <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
