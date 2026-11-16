import CoreGraphics
import Foundation
import Synchronization

/// Laid-out pieces shared by one agent's rows (ADR 0014, #731: cache per block, not per row): a reply that grows lays out
/// only its new pieces, and a finished one never again at the same width. Thread-safe: builders fill it off main.
final class TranscriptPieceCache: Sendable {
    struct Key: Hashable, Sendable {
        let row: ProseRow
        let width: Double
        let bodySize: Double
    }

    private struct State {
        var pieces: [Key: PieceLayout] = [:]
        var builds = 0
    }

    private let state = Mutex(State())

    /// Pieces laid out (misses) so far.
    var builds: Int { state.withLock { $0.builds } }
    var count: Int { state.withLock { $0.pieces.count } }

    /// `key`'s piece, laid out by `make` on a miss (outside the lock: two builders may both lay out one key).
    func piece(_ key: Key, make: () -> PieceLayout) -> PieceLayout {
        if let hit = state.withLock({ $0.pieces[key] }) { return hit }
        let piece = make()
        state.withLock {
            $0.pieces[key] = piece
            $0.builds += 1
        }
        return piece
    }

    /// Drops every piece but `keys`.
    func retain(_ keys: Set<Key>) {
        state.withLock { state in state.pieces = state.pieces.filter { keys.contains($0.key) } }
    }
}

/// Row -> layout (ADR 0014), off main. nil = the row isn't custom drawn yet: its SwiftUI cell draws it (#729 moves kinds
/// over one sub-issue at a time; a reply with anything but prose waits for #737).
enum TranscriptLayoutBuilder {
    static func layout(_ row: TranscriptRow, version: Int, context: TranscriptLayoutContext, pieces: TranscriptPieceCache,
                       markdown: MarkdownBlockCache = .shared) -> RowLayout? {
        guard case .text(let id, let text, let isStreaming, _, _) = row else { return nil }
        // A streaming reply's text changes every chunk: its parses would flood the shared cache (#553). Its unfinished end
        // is closed as the streaming render closes it. Whole text per chunk for now: #738 parses only the tail.
        let blocks = isStreaming
            ? AgentMarkdown.parse(MarkdownTail.close(text), imageScheme: nil)
            : markdown.cached(text, linkingFiles: context.linkingFiles) ?? markdown.parse(text, linkingFiles: context.linkingFiles)
        var proseBlocks: [[ProseRow]] = []
        for block in blocks {
            guard case .prose(let rows) = block else { return nil }
            proseBlocks.append(rows)
        }
        let inset = TranscriptRowInsets.standard
        var y = inset
        var placed: [RowLayout.PlacedPiece] = []
        var keys: [TranscriptPieceCache.Key] = []
        for (blockIndex, rows) in proseBlocks.enumerated() {
            if blockIndex > 0 { y += Double(Spacing.m) }
            for index in rows.indices {
                let space = ProseRows.space(above: index, in: rows, bodySize: context.bodySize)
                y += space
                let key = TranscriptPieceCache.Key(row: rows[index], width: context.width, bodySize: context.bodySize)
                let piece = pieces.piece(key) { ProsePieceLayout.make(rows[index], context: context) }
                keys.append(key)
                placed.append(.init(layout: piece, origin: CGPoint(x: 0, y: y),
                                    quoteBarAbove: ProseRows.barJoinsAbove(index, in: rows) ? space : 0))
                y += piece.height
            }
        }
        return RowLayout(id: id, version: version, context: context, pieces: placed, height: y + inset + context.actionStrip,
                         pieceKeys: keys)
    }
}

/// One prose row (ADR 0010's `ProseRow`) as a piece: its text at `textX` with every wrapped line under it, its marker
/// trailing-aligned in the marker column on the text's first baseline, its quote bar. Widths scale as `ProseRows` does.
enum ProsePieceLayout {
    static func make(_ row: ProseRow, context: TranscriptLayoutContext) -> PieceLayout {
        let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
        let scale = ProseRows.scale(bodySize: context.bodySize)
        let textX = row.textX * scale
        let column = min(context.width, TranscriptType.proseWidth(bodySize: context.bodySize))
        let role: TextRole = row.quoteBar == nil ? .primary : .secondary
        let text = TextLayout(TranscriptText.attributed(row.text, fonts: fonts, role: role), x: 0, width: column - textX,
                              lineSpacing: TranscriptType.lineSpacing(bodySize: context.bodySize))
        let textAscent = text.lines.first?.ascent ?? 0
        var texts: [PieceLayout.PlacedText] = []
        var textTop = 0.0
        var height = text.height
        if let marker = row.marker {
            let layout = TextLayout(TranscriptText.plain(marker, font: fonts.marker, role: .secondary), x: 0,
                                    width: .greatestFiniteMagnitude, lineSpacing: 0)
            let line = layout.lines.first
            let markerAscent = line?.ascent ?? 0
            textTop = max(0, markerAscent - textAscent)
            let right = (row.leading + row.markerColumn - AgentMarkdown.markerGap) * scale
            let origin = CGPoint(x: right - (line?.width ?? 0), y: textTop + textAscent - markerAscent)
            texts.append(.init(layout: layout, origin: origin, role: .marker))
            height = max(textTop + text.height, origin.y + layout.height)
        }
        texts.insert(.init(layout: text, origin: CGPoint(x: textX, y: textTop), role: .body), at: 0)
        let bar = row.quoteBar.map { CGRect(x: $0 * scale, y: 0, width: AgentMarkdown.quoteBarWidth, height: height) }
        return PieceLayout(texts: texts, quoteBar: bar, height: height)
    }
}

/// Fonts per body size, made once (a body size changes only with Dynamic Type).
enum TranscriptFontsCache {
    private static let fontsBySize = Mutex<[Double: TranscriptFonts]>([:])

    static func fonts(bodySize: Double) -> TranscriptFonts {
        if let hit = fontsBySize.withLock({ $0[bodySize] }) { return hit }
        let fonts = TranscriptFonts.make(bodySize: bodySize)
        fontsBySize.withLock { $0[bodySize] = fonts }
        return fonts
    }
}
