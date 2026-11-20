import Foundation

/// Markdown editing in the composer (#129), on display text (UTF-16; a chip is one U+FFFC, never inside an edit's
/// replacement, so chips survive): formatting shortcuts that wrap or unwrap the selection, Shift-Return continuing a list
/// or quote, Tab/Shift-Tab nesting list items. Edits are small changes (insertions/deletions around text), never a
/// rewrite of the selection. Shared with the iOS twin (#437).
enum ComposerMarkdownEditing {
    /// One replacement in the text before the edit.
    struct Change: Equatable, Sendable {
        var range: Range<Int>
        var replacement: String
    }

    /// Changes ascending and disjoint (in the text before the edit); `selection` in the text after it.
    struct Edit: Equatable, Sendable {
        var changes: [Change]
        var selection: Range<Int>
    }

    enum Format: Equatable, Sendable {
        case strong, emphasis, code, strike, link

        var delimiter: String {
            switch self {
            case .strong: "**"
            case .emphasis: "*"
            case .code: "`"
            case .strike: "~~"
            case .link: ""
            }
        }
    }

    /// ⌘B ⌘I ⌘E ⇧⌘X ⌘K; any other modifier (or none of them) is no format.
    static func shortcut(key: String, command: Bool, shift: Bool, option: Bool, control: Bool) -> Format? {
        guard command, !option, !control else { return nil }
        switch (key.lowercased(), shift) {
        case ("b", false): return .strong
        case ("i", false): return .emphasis
        case ("e", false): return .code
        case ("x", true): return .strike
        case ("k", false): return .link
        default: return nil
        }
    }

    static func apply(_ edit: Edit, to text: String) -> String {
        let out = NSMutableString(string: text)
        for change in edit.changes.reversed() {
            out.replaceCharacters(in: NSRange(location: change.range.lowerBound, length: change.range.count), with: change.replacement)
        }
        return out as String
    }

    // MARK: Format

    static func format(_ format: Format, text: String, selection: Range<Int>) -> Edit {
        let units = Array(text.utf16)
        let selection = selection.clamped(to: 0..<units.count)
        if format == .link { return link(selection) }
        let lines = lineRanges(units, covering: selection)
        if lines.count > 1 {
            return format == .code ? fence(units, selection) : wrapEachLine(format, units, selection, lines)
        }
        if let unwrap = unwrap(format, units, selection) { return unwrap }
        let delimiter = format.delimiter
        let length = delimiter.utf16.count
        return Edit(changes: [Change(range: selection.lowerBound..<selection.lowerBound, replacement: delimiter),
                              Change(range: selection.upperBound..<selection.upperBound, replacement: delimiter)],
                    selection: selection.lowerBound + length..<selection.upperBound + length)
    }

    private static func link(_ selection: Range<Int>) -> Edit {
        if selection.isEmpty {
            return Edit(changes: [Change(range: selection, replacement: "[]()")], selection: selection.lowerBound + 1..<selection.lowerBound + 1)
        }
        let caret = selection.upperBound + 3
        return Edit(changes: [Change(range: selection.lowerBound..<selection.lowerBound, replacement: "["),
                              Change(range: selection.upperBound..<selection.upperBound, replacement: "]()")],
                    selection: caret..<caret)
    }

    /// The delimiter around the selection (outside it, or as its own first and last characters) taken off; nil when it
    /// isn't wrapped. `*` runs tell emphasis (odd) from strong (two or more) apart.
    private static func unwrap(_ format: Format, _ units: [UInt16], _ selection: Range<Int>) -> Edit? {
        let unit = format.delimiter.utf16.first ?? 0
        let length = format.delimiter.utf16.count
        func fits(_ run: Int) -> Bool {
            switch format {
            case .emphasis: run % 2 == 1
            case .strong, .strike: run >= 2
            case .code: run >= 1
            case .link: false
            }
        }
        var before = 0
        while selection.lowerBound - before > 0, units[selection.lowerBound - before - 1] == unit { before += 1 }
        var after = 0
        while selection.upperBound + after < units.count, units[selection.upperBound + after] == unit { after += 1 }
        if fits(before), fits(after) {
            return Edit(changes: [Change(range: selection.lowerBound - length..<selection.lowerBound, replacement: ""),
                                  Change(range: selection.upperBound..<selection.upperBound + length, replacement: "")],
                        selection: selection.lowerBound - length..<selection.upperBound - length)
        }
        var inside = 0
        while selection.lowerBound + inside < selection.upperBound, units[selection.lowerBound + inside] == unit { inside += 1 }
        var insideEnd = 0
        while selection.upperBound - insideEnd > selection.lowerBound + inside, units[selection.upperBound - insideEnd - 1] == unit {
            insideEnd += 1
        }
        guard fits(inside), fits(insideEnd), selection.count > 2 * length else { return nil }
        return Edit(changes: [Change(range: selection.lowerBound..<selection.lowerBound + length, replacement: ""),
                              Change(range: selection.upperBound - length..<selection.upperBound, replacement: "")],
                    selection: selection.lowerBound..<selection.upperBound - 2 * length)
    }

    /// Inline spans never cross a line: each line's selected, non-empty part is wrapped.
    private static func wrapEachLine(_ format: Format, _ units: [UInt16], _ selection: Range<Int>, _ lines: [Range<Int>]) -> Edit {
        let delimiter = format.delimiter
        var changes: [Change] = []
        for line in lines {
            let part = line.clamped(to: selection)
            guard !part.isEmpty else { continue }
            changes.append(Change(range: part.lowerBound..<part.lowerBound, replacement: delimiter))
            changes.append(Change(range: part.upperBound..<part.upperBound, replacement: delimiter))
        }
        return Edit(changes: changes, selection: map(selection.lowerBound, through: changes, after: true)..<map(selection.upperBound, through: changes, after: false))
    }

    /// Code over several lines: a fenced block on lines of its own.
    private static func fence(_ units: [UInt16], _ selection: Range<Int>) -> Edit {
        let atLineStart = selection.lowerBound == 0 || isLineBreak(units[selection.lowerBound - 1])
        let atLineEnd = selection.upperBound == units.count || isLineBreak(units[selection.upperBound])
        let changes = [Change(range: selection.lowerBound..<selection.lowerBound, replacement: (atLineStart ? "" : "\n") + "```\n"),
                       Change(range: selection.upperBound..<selection.upperBound, replacement: "\n```" + (atLineEnd ? "" : "\n"))]
        return Edit(changes: changes, selection: map(selection.lowerBound, through: changes, after: true)..<map(selection.upperBound, through: changes, after: false))
    }

    // MARK: New line

    /// Shift-Return in a list item or quote: the next item (same marker, a number one up) or quote line; on an empty
    /// item it ends the list (a nested one moves out a level first). Nil = a plain line break.
    static func newLine(text: String, selection: Range<Int>) -> Edit? {
        let units = Array(text.utf16)
        let selection = selection.clamped(to: 0..<units.count)
        let lineRange = lineRange(units, at: selection.lowerBound)
        guard let line = ListLine(units[lineRange]), selection.lowerBound >= line.content else { return nil }
        let empty = selection.isEmpty && units[line.content..<lineRange.upperBound].allSatisfy { $0 == space }
        if empty {
            if line.marker != nil, !line.indent.isEmpty { return outdent(text: text, selection: selection) }
            let removed = (line.marker == nil ? line.quote.lowerBound : line.indent.lowerBound)..<lineRange.upperBound
            return Edit(changes: [Change(range: removed, replacement: "")], selection: removed.lowerBound..<removed.lowerBound)
        }
        var next = "\n" + string(units[line.quote]) + string(units[line.indent])
        if let marker = line.marker {
            next += line.number.map { "\($0 + 1)" + string(units[(marker.upperBound - 1)..<marker.upperBound]) } ?? string(units[marker])
            next += " "
        }
        let caret = selection.lowerBound + next.utf16.count
        return Edit(changes: [Change(range: selection, replacement: next)], selection: caret..<caret)
    }

    // MARK: Indent

    /// Tab: each list item the selection touches nests under the item before it (its content column, CommonMark's
    /// nesting); a numbered one takes the number after its new level's previous sibling, else 1. Nil when the first line
    /// touched isn't a list item (Tab keeps its other meanings); an item that can't move stays (still handled).
    static func indent(text: String, selection: Range<Int>) -> Edit? {
        reindent(text: text, selection: selection) { lines, index in
            let line = lines[index]
            for previous in lines[..<index].reversed() {
                guard let item = previous.item, item.depth == line.item?.depth else { return nil }
                if item.indentWidth == line.item?.indentWidth { return item.contentColumn }
                if item.indentWidth < line.item?.indentWidth ?? 0 { return nil }
            }
            return nil
        }
    }

    /// Shift-Tab: each list item the selection touches moves to its parent's level (none = stays).
    static func outdent(text: String, selection: Range<Int>) -> Edit? {
        reindent(text: text, selection: selection) { lines, index in
            guard let width = lines[index].item?.indentWidth, width > 0 else { return nil }
            for previous in lines[..<index].reversed() {
                guard let item = previous.item, item.depth == lines[index].item?.depth else { return 0 }
                if item.indentWidth < width { return item.indentWidth }
            }
            return 0
        }
    }

    /// A line of the text for re-indenting: its range and, for a list item, its parts (indent width counted after the
    /// quote prefix).
    private struct IndentLine {
        struct Item {
            var depth: Int
            var indentWidth: Int
            var markerWidth: Int
            var contentColumn: Int { indentWidth + markerWidth + 1 }
            var number: Int?
        }

        var range: Range<Int>
        var item: Item?
    }

    private static func reindent(text: String, selection: Range<Int>, newIndent: ([IndentLine], Int) -> Int?) -> Edit? {
        let units = Array(text.utf16)
        let selection = selection.clamped(to: 0..<units.count)
        var lines = allLines(units).map { range -> IndentLine in
            guard let line = ListLine(units[range]), let marker = line.marker else { return IndentLine(range: range) }
            let depth = units[line.quote].filter { $0 == greaterThan }.count
            return IndentLine(range: range, item: .init(depth: depth, indentWidth: line.indent.count, markerWidth: marker.count, number: line.number))
        }
        guard let first = lines.firstIndex(where: { $0.range.contains(selection.lowerBound) || $0.range.upperBound == selection.lowerBound }),
              lines[first].item != nil else { return nil }
        var last = first
        while last + 1 < lines.count, lines[last + 1].range.lowerBound < selection.upperBound { last += 1 }
        var changes: [Change] = []
        for index in first...last {
            guard var item = lines[index].item, let width = newIndent(lines, index), width != item.indentWidth,
                  let parsed = ListLine(units[lines[index].range]), let marker = parsed.marker else { continue }
            item.indentWidth = width
            changes.append(Change(range: parsed.indent, replacement: String(repeating: " ", count: width)))
            if let number = item.number {
                let renumbered = siblingNumber(before: index, at: width, depth: item.depth, in: lines).map { $0 + 1 } ?? (width > (lines[index].item?.indentWidth ?? 0) ? 1 : number)
                if renumbered != number {
                    changes.append(Change(range: marker.lowerBound..<marker.upperBound - 1, replacement: "\(renumbered)"))
                    item.number = renumbered
                    item.markerWidth = "\(renumbered)".utf16.count + 1
                }
            }
            lines[index].item = item
        }
        return Edit(changes: changes, selection: map(selection.lowerBound, through: changes, after: false)..<map(selection.upperBound, through: changes, after: false))
    }

    /// The number of the item before `index` at `width` (the new level's previous sibling), if it is numbered.
    private static func siblingNumber(before index: Int, at width: Int, depth: Int, in lines: [IndentLine]) -> Int? {
        for previous in lines[..<index].reversed() {
            guard let item = previous.item, item.depth == depth, item.indentWidth >= width else { return nil }
            if item.indentWidth == width { return item.number }
        }
        return nil
    }

    // MARK: Lines

    /// A line that is a list item or a quote: `quote` = its `>` prefix (each `>` and the one space after it), `indent` =
    /// the spaces after that, `marker` = `-`/`*`/`+` or 1-9 digits and `.`/`)` (followed by a space), `content` = where
    /// the text starts. Offsets are those of the slice (the whole text's).
    struct ListLine: Equatable {
        var quote: Range<Int>
        var indent: Range<Int>
        var marker: Range<Int>?
        var number: Int?
        var content: Int

        init?(_ units: ArraySlice<UInt16>) {
            var index = units.startIndex
            let end = units.endIndex
            while index < end, units[index] == greaterThan {
                index += 1
                if index < end, units[index] == space { index += 1 }
            }
            quote = units.startIndex..<index
            let indentStart = index
            while index < end, units[index] == space { index += 1 }
            indent = indentStart..<index
            content = index
            if index < end, [hyphen, asterisk, plus].contains(units[index]), index + 1 < end, units[index + 1] == space {
                marker = index..<index + 1
                content = index + 2
            } else {
                var digits = index
                while digits < end, digits - index < 10, (0x30...0x39).contains(units[digits]) { digits += 1 }
                if (1...9).contains(digits - index), digits + 1 < end, units[digits] == period || units[digits] == closeParen, units[digits + 1] == space {
                    marker = index..<digits + 1
                    number = Int(String(decoding: units[index..<digits], as: UTF16.self))
                    content = digits + 2
                }
            }
            guard marker != nil || !quote.isEmpty else { return nil }
            if marker == nil { indent = indentStart..<indentStart; content = indentStart }
        }
    }

    private static func allLines(_ units: [UInt16]) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        for (index, unit) in units.enumerated() where isLineBreak(unit) {
            lines.append(start..<index)
            start = index + 1
        }
        lines.append(start..<units.count)
        return lines
    }

    private static func lineRange(_ units: [UInt16], at offset: Int) -> Range<Int> {
        var start = offset
        while start > 0, !isLineBreak(units[start - 1]) { start -= 1 }
        var end = offset
        while end < units.count, !isLineBreak(units[end]) { end += 1 }
        return start..<end
    }

    private static func lineRanges(_ units: [UInt16], covering selection: Range<Int>) -> [Range<Int>] {
        allLines(units).filter { $0.upperBound >= selection.lowerBound && $0.lowerBound <= selection.upperBound }
    }

    /// An offset in the text before `changes` in the text after them; at an insertion it stays before it unless `after`.
    private static func map(_ offset: Int, through changes: [Change], after: Bool) -> Int {
        var shift = 0
        for change in changes {
            let range = change.range
            let length = change.replacement.utf16.count
            if offset < range.lowerBound || (offset == range.lowerBound && !after) { break }
            guard offset < range.upperBound else {
                shift += length - range.count
                continue
            }
            return range.lowerBound + shift + length   // inside a replaced range: after its replacement
        }
        return offset + shift
    }

    private static func string(_ units: ArraySlice<UInt16>) -> String { String(decoding: units, as: UTF16.self) }
    private static func isLineBreak(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }

    private static let space: UInt16 = 0x20
    private static let greaterThan: UInt16 = 0x3E
    private static let hyphen: UInt16 = 0x2D
    private static let asterisk: UInt16 = 0x2A
    private static let plus: UInt16 = 0x2B
    private static let period: UInt16 = 0x2E
    private static let closeParen: UInt16 = 0x29
}
