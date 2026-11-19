import CoreGraphics
import Foundation

/// A caret in a drawn row's text (#740): the row, which of its selectable texts (`RowLayout.selectableTexts` order) and a
/// UTF-16 offset in it. Ordered within one row; transcript-wide selection (later) orders rows by the transcript's order.
struct TranscriptTextPosition: Hashable, Sendable {
    let row: String
    let text: Int
    let offset: Int

    /// Whether it comes before `other` (same row).
    func precedes(_ other: TranscriptTextPosition) -> Bool {
        (text, offset) < (other.text, other.offset)
    }
}

/// A selection over drawn rows (#740): where it started (`anchor`, kept while extending) and where it ends (`focus`).
/// Within one reply now (ADR 0014): both in one row. A selection model over rows, not cells: it outlives cell reuse.
struct TranscriptSelection: Equatable, Sendable {
    var anchor: TranscriptTextPosition
    var focus: TranscriptTextPosition

    init(anchor: TranscriptTextPosition, focus: TranscriptTextPosition) {
        self.anchor = anchor
        self.focus = focus
    }

    init(_ start: TranscriptTextPosition, _ end: TranscriptTextPosition) {
        self.init(anchor: start, focus: end)
    }

    var row: String { anchor.row }
    var start: TranscriptTextPosition { focus.precedes(anchor) ? focus : anchor }
    var end: TranscriptTextPosition { focus.precedes(anchor) ? anchor : focus }
    var isEmpty: Bool { anchor == focus }
}

/// How far a click selects: a caret (drag), the word under it (double-click), its paragraph (triple-click).
enum SelectionGranularity: Sendable {
    case character, word, paragraph

    /// A click count's granularity.
    init(clickCount: Int) {
        self = clickCount >= 3 ? .paragraph : clickCount == 2 ? .word : .character
    }
}

extension RowLayout {
    /// A text a selection runs over, in reading order (#740): a piece's list marker before its text, a code block's code
    /// (never its language label, `PieceLayout.Role.chrome`), a table's cells row by row.
    struct SelectableText: Sendable {
        let piece: Int
        let layout: TextLayout
        /// Piece-relative, or the clip content's when `clip` is set.
        let origin: CGPoint
        /// The clip slot drawing it (a wide code block or table): drawn at the slot's scroll offset.
        let clip: ClipSlot?
        /// What separates it from the text before it when copied: " " after a marker, a tab between cells on one line, a
        /// newline below in one piece or between list items, a blank line between blocks.
        let separator: String
    }

    /// Whether `piece` draws once the row has settled in `expansion` (the cell's `isShown` without a collapse under way).
    func shows(_ piece: PlacedPiece, in expansion: Expansion) -> Bool {
        let expanded = collapsedHeight != nil && (expansion[expansionID] ?? false)
        if piece.expandedOnly { return expanded }
        if piece.collapsedOnly { return !expanded }
        if let condition = piece.shownWhen {
            let fold = folds.first { $0.key == condition.key }
            guard (expansion[condition.key] ?? fold?.expandsByDefault ?? false) == condition.expanded else { return false }
        }
        return !FoldGeometry(folds: folds, expansion: expansion)
            .hides(top: piece.origin.y, bottom: piece.origin.y + piece.layout.height)
    }

    /// The row's selectable texts in reading order, every piece (shown or not: positions index this list whatever the
    /// expansion).
    var selectableTexts: [SelectableText] {
        var result: [SelectableText] = []
        var previous: (piece: Int, text: PieceLayout.PlacedText, pieceHasMarker: Bool)?
        for (index, placed) in pieces.enumerated() {
            var own: [(PieceLayout.PlacedText, ClipSlot?)] = placed.layout.texts
                .filter { $0.role != .chrome }
                .sorted { $0.role == .marker && $1.role != .marker }
                .map { ($0, nil) }
            for case .clip(let slot) in placed.layout.decorations {
                own += slot.content.texts.filter { $0.role != .chrome }.map { ($0, slot) }
            }
            let hasMarker = placed.layout.texts.contains { $0.role == .marker }
            for (text, clip) in own {
                let separator: String
                if let previous {
                    if previous.piece == index {
                        if previous.text.role == .marker {
                            separator = " "
                        } else {
                            separator = text.origin.y >= previous.text.origin.y + previous.text.layout.height - 0.5 ? "\n" : "\t"
                        }
                    } else {
                        separator = previous.pieceHasMarker && hasMarker ? "\n" : "\n\n"
                    }
                } else {
                    separator = ""
                }
                result.append(SelectableText(piece: index, layout: text.layout, origin: text.origin, clip: clip,
                                             separator: separator))
                previous = (index, text, hasMarker)
            }
        }
        return result
    }
}

/// A row's selectable texts where they draw in one state (#740): hit-testing to a caret, highlight rects, the copied
/// string, word/paragraph ranges. Built from the row's layout, its fold geometry, which pieces show and the clip slots'
/// scroll offsets (the cell's), in row coordinates (x = 0 at the layout's left). AppKit/UIKit-free: both cells use it.
struct RowTextMap {
    struct Shown {
        /// Index in `texts`.
        let index: Int
        let text: RowLayout.SelectableText
        /// Where the text's origin draws (a clip's content at its scroll offset).
        let origin: CGPoint
        /// What of it shows: its piece as drawn (cut by a fold or clamp), within its clip frame.
        let visible: CGRect

        var top: Double { origin.y + (text.layout.lines.first?.top ?? 0) }
        var bottom: Double { origin.y + text.layout.height }
        var minX: Double { origin.x + (text.layout.lines.map { $0.origin.x }.min() ?? 0) }
        var maxX: Double { origin.x + (text.layout.lines.map { $0.origin.x + $0.width }.max() ?? 0) }
    }

    let row: String
    let texts: [RowLayout.SelectableText]
    /// The texts that draw, in reading order.
    let shown: [Shown]

    init(_ layout: RowLayout, geometry: FoldGeometry, isShown: (RowLayout.PlacedPiece) -> Bool,
         scroll: (ClipSlot) -> Double = { _ in 0 }) {
        row = layout.id
        texts = layout.selectableTexts
        var shown: [Shown] = []
        for (index, text) in texts.enumerated() {
            let placed = layout.pieces[text.piece]
            guard isShown(placed),
                  let piece = layout.shownRect(CGRect(x: 0, y: 0, width: .greatestFiniteMagnitude / 4,
                                                      height: placed.layout.height), of: placed, in: geometry)
            else { continue }
            let top = piece.minY, x = Double(placed.origin.x)
            var origin = CGPoint(x: x + text.origin.x, y: top + text.origin.y)
            var visible = CGRect(x: -CGFloat.greatestFiniteMagnitude / 4, y: piece.minY,
                                 width: .greatestFiniteMagnitude / 2, height: piece.height)
            if let clip = text.clip {
                let frame = clip.rect.offsetBy(dx: x, dy: top)
                origin = CGPoint(x: frame.minX + text.origin.x - scroll(clip), y: frame.minY + text.origin.y)
                visible = visible.intersection(frame)
                guard !visible.isNull, visible.height > 0 else { continue }
            }
            shown.append(Shown(index: index, text: text, origin: origin, visible: visible))
        }
        self.shown = shown
    }

    /// The row as it settles in `expansion` (no collapse under way, clips unscrolled): what a row off screen copies.
    init(_ layout: RowLayout, expansion: Expansion) {
        let expansion = layout.expansion { key, defaultValue in expansion[key] ?? defaultValue }
        self.init(layout, geometry: FoldGeometry(folds: layout.folds, expansion: expansion),
                  isShown: { layout.shows($0, in: expansion) })
    }

    // MARK: Hit-testing

    /// The caret nearest `point`: on the text whose lines' band holds it (a point inside a clip frame: that clip's
    /// texts first), the one under or nearest it across; between texts the start of the next; past the last its end.
    func position(at point: CGPoint) -> TranscriptTextPosition? {
        guard !shown.isEmpty else { return nil }
        let inClip = shown.filter { $0.text.clip != nil && $0.visible.contains(point) }
        let candidates = inClip.isEmpty ? shown : inClip
        let band = candidates.filter { point.y >= $0.top && point.y < $0.bottom }
        let target: Shown
        if !band.isEmpty {
            target = band.min { distance(point.x, $0) < distance(point.x, $1) } ?? band[0]
        } else if let next = candidates.first(where: { $0.top > point.y }) {
            return TranscriptTextPosition(row: row, text: next.index, offset: 0)
        } else {
            let last = candidates[candidates.count - 1]
            return TranscriptTextPosition(row: row, text: last.index, offset: last.text.layout.length)
        }
        let offset = target.text.layout.index(at: CGPoint(x: point.x - target.origin.x, y: point.y - target.origin.y))
        return TranscriptTextPosition(row: row, text: target.index, offset: offset)
    }

    private func distance(_ x: Double, _ text: Shown) -> Double {
        x < text.minX ? text.minX - x : x > text.maxX ? x - text.maxX : 0
    }

    // MARK: Ranges

    /// `position` clamped to the texts (a streamed row's text changed under it).
    func clamped(_ position: TranscriptTextPosition) -> TranscriptTextPosition {
        guard !texts.isEmpty else { return TranscriptTextPosition(row: row, text: 0, offset: 0) }
        if position.text >= texts.count {
            return TranscriptTextPosition(row: row, text: texts.count - 1, offset: texts[texts.count - 1].layout.length)
        }
        return TranscriptTextPosition(row: row, text: position.text,
                                      offset: min(max(position.offset, 0), texts[position.text].layout.length))
    }

    /// The UTF-16 range `selection` covers in text `index` (nil: none of it).
    func range(of selection: TranscriptSelection, in index: Int) -> NSRange? {
        let start = clamped(selection.start), end = clamped(selection.end)
        guard index >= start.text, index <= end.text, index < texts.count else { return nil }
        let from = index == start.text ? start.offset : 0
        let to = index == end.text ? end.offset : texts[index].layout.length
        return to > from ? NSRange(location: from, length: to - from) : nil
    }

    /// The highlight: per line of each shown text the selection covers, cut to what shows of it.
    func rects(for selection: TranscriptSelection) -> [CGRect] {
        guard selection.row == row, !selection.isEmpty else { return [] }
        return shown.flatMap { text -> [CGRect] in
            guard let range = range(of: selection, in: text.index) else { return [] }
            return text.text.layout.rects(for: range).compactMap { rect in
                let placed = rect.offsetBy(dx: text.origin.x, dy: text.origin.y).intersection(text.visible)
                return placed.isNull || placed.isEmpty ? nil : placed
            }
        }
    }

    /// The highlight split by what draws it: the row's own texts' rects (row coordinates), and each clip slot's in its
    /// content's coordinates (they scroll with it).
    func highlights(for selection: TranscriptSelection) -> (row: [CGRect], clips: [(slot: ClipSlot, rects: [CGRect])]) {
        guard selection.row == row, !selection.isEmpty else { return ([], []) }
        var own: [CGRect] = [], clips: [(slot: ClipSlot, rects: [CGRect])] = []
        for text in shown {
            guard let range = range(of: selection, in: text.index) else { continue }
            let rects = text.text.layout.rects(for: range)
            guard let slot = text.text.clip else {
                own += rects.compactMap { rect in
                    let placed = rect.offsetBy(dx: text.origin.x, dy: text.origin.y).intersection(text.visible)
                    return placed.isNull || placed.isEmpty ? nil : placed
                }
                continue
            }
            let inContent = rects.map { $0.offsetBy(dx: text.text.origin.x, dy: text.text.origin.y) }
            if let index = clips.firstIndex(where: { $0.slot == slot }) {
                clips[index].rects += inContent
            } else {
                clips.append((slot, inContent))
            }
        }
        return (own, clips)
    }

    /// What `selection` copies: the shown texts it covers, each after its separator (none before the first), chip
    /// padding (narrow no-break spaces) out.
    func string(for selection: TranscriptSelection) -> String {
        guard selection.row == row else { return "" }
        var result = ""
        var first = true
        for text in shown {
            guard let range = range(of: selection, in: text.index) else { continue }
            if !first { result += text.text.separator }
            first = false
            result += (text.text.layout.string.string as NSString).substring(with: range)
        }
        return result.replacingOccurrences(of: AgentMarkdown.chipPad, with: "")
    }

    /// Every shown text, first to last (Select All within the row); nil: nothing shows.
    func all() -> TranscriptSelection? {
        guard let first = shown.first, let last = shown.last else { return nil }
        return TranscriptSelection(TranscriptTextPosition(row: row, text: first.index, offset: 0),
                                   TranscriptTextPosition(row: row, text: last.index, offset: last.text.layout.length))
    }

    /// The range `granularity` selects around `position`: itself (a caret), the word holding it (else the character
    /// there), or its paragraph (the text between hard breaks, the break out).
    func expand(_ position: TranscriptTextPosition, by granularity: SelectionGranularity) -> TranscriptSelection {
        let position = clamped(position)
        guard position.text < texts.count else { return TranscriptSelection(position, position) }
        let string = texts[position.text].layout.string.string as NSString
        let range: NSRange
        switch granularity {
        case .character:
            range = NSRange(location: position.offset, length: 0)
        case .word:
            range = Self.word(in: string, at: position.offset)
        case .paragraph:
            var paragraph = string.paragraphRange(for: NSRange(location: min(position.offset, string.length), length: 0))
            while paragraph.length > 0, Self.isBreak(string.character(at: NSMaxRange(paragraph) - 1)) { paragraph.length -= 1 }
            range = paragraph
        }
        return TranscriptSelection(TranscriptTextPosition(row: row, text: position.text, offset: range.location),
                                   TranscriptTextPosition(row: row, text: position.text, offset: NSMaxRange(range)))
    }

    /// A drag from `anchor` (what the click selected) to `position`, both ends grown by `granularity`: the selection
    /// keeps all of the anchor's range and reaches the far end of the range at `position`.
    func extend(_ anchor: TranscriptSelection, to position: TranscriptTextPosition,
                by granularity: SelectionGranularity) -> TranscriptSelection {
        let target = expand(position, by: granularity)
        if target.start.precedes(anchor.start) { return TranscriptSelection(anchor: anchor.end, focus: target.start) }
        return TranscriptSelection(anchor: anchor.start, focus: target.end.precedes(anchor.end) ? anchor.end : target.end)
    }

    private static func isBreak(_ character: unichar) -> Bool { character == 0x0A || character == 0x0D || character == 0x2029 }

    /// The word holding `offset` (or ending at it, at a word's end), else the composed character there.
    static func word(in string: NSString, at offset: Int) -> NSRange {
        guard string.length > 0 else { return NSRange(location: 0, length: 0) }
        var found: NSRange?
        let probe = min(offset, string.length - 1)
        let window = string.paragraphRange(for: NSRange(location: probe, length: 0))
        string.enumerateSubstrings(in: window, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if NSLocationInRange(probe, range) || (offset == NSMaxRange(range) && offset == string.length) {
                found = range
                stop.pointee = true
            }
        }
        if let found { return found }
        return string.rangeOfComposedCharacterSequence(at: probe)
    }
}
