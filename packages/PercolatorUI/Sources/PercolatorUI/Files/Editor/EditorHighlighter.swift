import Foundation
import PercolatorProtocol
import SwiftTreeSitter

/// Tree-sitter highlighting for the editor (#1170): the file is parsed once (off the main actor), then every edit is
/// applied to the tree and reparsed incrementally; colours are computed only for lines on screen that aren't current
/// (`styled`), so a keystroke in a 4 MiB file restyles the lines tree-sitter says changed, never the file. Hosts ask
/// `restyle(visible:)` after each change and scroll and paint what it returns.
@MainActor
public final class EditorHighlighter {
    /// A range to repaint: plain text colour over `range`, then `spans` (UTF-16, absolute).
    public struct Restyle: Equatable, Sendable {
        public let range: Range<Int>
        public let spans: [HighlightSpan]
    }

    private let grammar: Languages.Grammar?
    private let parser = Parser()
    private var tree: MutableTree?
    /// UTF-16 ranges whose colours are current.
    public private(set) var styled = IndexSet()
    /// +1 per edit: a load whose text an edit overtook is thrown away (and started again).
    private var generation = 0
    private var loading: Task<Void, Never>?
    /// The last `load`'s arguments: a failed incremental reparse starts it over.
    private var reloadArguments: (text: @MainActor () -> String, ready: @MainActor () -> Void)?

    /// `language`: a code block tag or file extension (`DiffPresentation.language(forPath:)`); nil or unknown = plain.
    public init(language: String?) {
        grammar = Languages.canonical(language).flatMap(Languages.grammar(for:))
        if let grammar { try? parser.setLanguage(grammar.language) }
    }

    /// The file has a grammar (else nothing is ever coloured).
    public var highlights: Bool { grammar != nil }
    /// A parsed tree is ready.
    public var isReady: Bool { tree != nil }

    /// Parses `text` off the main actor; `ready` runs on the main actor once the tree is in (not if an edit overtook the
    /// load or `cancel` ran: `text` is asked again and the load starts over).
    public func load(_ text: @escaping @MainActor () -> String, ready: @escaping @MainActor () -> Void) {
        loading?.cancel()
        guard let grammar else { return }
        reloadArguments = (text, ready)
        let started = generation
        let source = text()
        loading = Task { [weak self] in
            let parsed = await HighlightedText.cancellable { () -> Tree? in
                let parser = Parser()
                guard (try? parser.setLanguage(grammar.language)) != nil else { return nil }
                return parser.parse(source)?.copy()
            }
            guard let self, !Task.isCancelled, let parsed = parsed ?? nil else { return }
            guard started == generation else { return load(text, ready: ready) }
            tree = parsed.mutableCopy()
            styled = IndexSet()
            loading = nil
            ready()
        }
    }

    public func cancel() {
        loading?.cancel()
        loading = nil
        reloadArguments = nil
    }

    /// Every line counts as unpainted.
    public func invalidate() { styled = IndexSet() }

    /// Takes `op` (against the text before it) into the tree and drops the colours it may have changed: its own lines and
    /// every range the reparse reports. `lines` = the index before the op, `after` = the index once it applied, `text` the
    /// text now (UTF-16).
    public func apply(_ op: TextOp, before lines: EditorLineIndex, after: EditorLineIndex, text: NSString) {
        generation += 1
        let inserted = op.text.utf16.count
        styled = Self.shifted(styled, by: op)
        guard let tree else { return }
        let edit = InputEdit(
            startByte: op.offset * 2, oldEndByte: (op.offset + op.length) * 2, newEndByte: (op.offset + inserted) * 2,
            startPoint: Self.point(op.offset, in: lines), oldEndPoint: Self.point(op.offset + op.length, in: lines),
            newEndPoint: Self.point(op.offset + inserted, in: after)
        )
        tree.edit(edit)
        guard let reparsed = parser.parse(tree: tree, readBlock: Self.reader(text)) else {
            // No tree to go on from: parse the whole text again (colours stay as they are until it is in).
            self.tree = nil
            if let reloadArguments { load(reloadArguments.text, ready: reloadArguments.ready) }
            return
        }
        var stale = IndexSet(integersIn: Self.lines(around: op.offset ..< (op.offset + inserted), in: after))
        for changed in tree.changedRanges(from: reparsed) {
            let lower = Int(changed.bytes.lowerBound) / 2, upper = Int(changed.bytes.upperBound) / 2
            stale.formUnion(IndexSet(integersIn: Self.lines(around: lower ..< max(lower, upper), in: after)))
        }
        styled.subtract(stale)
        self.tree = reparsed
    }

    /// Colours for the not-yet-current lines of `visible` (UTF-16), which become current. Empty until the tree is ready.
    public func restyle(visible: Range<Int>, lines: EditorLineIndex, text: NSString) -> [Restyle] {
        guard let grammar, let tree, let root = tree.rootNode, !visible.isEmpty else { return [] }
        var missing = IndexSet(integersIn: Self.lines(around: visible, in: lines))
        missing.subtract(styled)
        guard !missing.isEmpty else { return [] }
        let context = Predicate.Context(textProvider: { range, _ in
            range.location >= 0 && NSMaxRange(range) <= text.length ? text.substring(with: range) : nil
        })
        var result: [Restyle] = []
        for range in missing.rangeView {
            let cursor = grammar.query.execute(node: root, in: tree)
            cursor.setByteRange(range: UInt32(range.lowerBound * 2) ..< UInt32(range.upperBound * 2))
            let spans = TreeSitterHighlighter.spans(cursor.resolve(with: context), length: text.length).compactMap { span -> HighlightSpan? in
                let lower = max(span.range.lowerBound, range.lowerBound), upper = min(span.range.upperBound, range.upperBound)
                return lower < upper ? HighlightSpan(range: lower ..< upper, kind: span.kind) : nil
            }
            result.append(Restyle(range: range, spans: spans))
            styled.insert(integersIn: range)
        }
        return result
    }

    /// `set` once `op` replaced its range: what lay after it moves with the text, the replaced part is no longer current.
    static func shifted(_ set: IndexSet, by op: TextOp) -> IndexSet {
        var result = set
        let end = op.offset + op.length
        result.remove(integersIn: op.offset ..< max(op.offset, end))
        let delta = op.text.utf16.count - op.length
        if delta > 0 {
            result.shift(startingAt: op.offset, by: delta)
        } else if delta < 0 {
            // Everything from the replaced range's end comes back by -delta (the replaced part is already out).
            result.shift(startingAt: end, by: delta)
        }
        return result
    }

    /// `range` widened to whole lines (with their breaks).
    static func lines(around range: Range<Int>, in lines: EditorLineIndex) -> Range<Int> {
        let first = lines.line(at: range.lowerBound)
        let last = lines.line(at: max(range.lowerBound, range.upperBound - 1))
        let upper = last + 1 < lines.lineCount ? lines.start(ofLine: last + 1) : lines.length
        return lines.start(ofLine: first) ..< max(lines.start(ofLine: first), upper)
    }

    private static func point(_ offset: Int, in lines: EditorLineIndex) -> Point {
        let line = lines.line(at: offset)
        return Point(row: line, column: (offset - lines.start(ofLine: line)) * 2)
    }

    /// Reads `text` for the parser in UTF-16LE chunks.
    private static func reader(_ text: NSString) -> Parser.ReadBlock {
        { byte, _ in
            let start = byte / 2
            guard start < text.length else { return nil }
            let count = min(4096, text.length - start)
            var buffer = [unichar](repeating: 0, count: count)
            text.getCharacters(&buffer, range: NSRange(location: start, length: count))
            return buffer.withUnsafeBytes { Data($0) }
        }
    }
}
