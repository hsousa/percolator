import CoreGraphics

/// THE line archetype as drawn (#1440, `TranscriptStyle.Line` at the context's body size): mark slot | gap | text |
/// trailing. Every line kind (tool, tool group and its entries and job lines, activity, thinking, notice, exit, turn
/// footer) places its mark and text through it, so marks and text line up down the transcript. SwiftUI twin: `LineStack`
/// with `RowIcon` / `LineGlyph`.
struct LineGeometry: Equatable {
    /// The square slot a mark centres in.
    let slot: Double
    /// A mark's glyph point size (the activity bubbles' square too).
    let glyph: Double
    /// Between the slot and the text.
    let gap: Double

    init(context: TranscriptLayoutContext) {
        let line = context.rowStyle.line
        slot = Double(line.markSlot)
        glyph = Double(line.glyphSize)
        gap = Double(line.gap)
    }

    /// Where a line's text starts (and what hangs under it: a job line, a live entry).
    var textX: Double { slot + gap }

    /// The top of a first text line `lineHeight` tall so its middle meets the slot's (0 when the text is taller).
    func textTop(lineHeight: Double) -> Double { max((slot - lineHeight) / 2, 0) }

    /// The slot centred on a line `midY` down.
    func slotRect(midY: Double) -> CGRect { CGRect(x: 0, y: midY - slot / 2, width: slot, height: slot) }

    /// A glyph-sized square centred in the slot on a line `midY` down (the activity bubbles).
    func glyphRect(midY: Double) -> CGRect {
        CGRect(x: (slot - glyph) / 2, y: midY - glyph / 2, width: glyph, height: glyph)
    }

    /// A line's mark: `symbol` unframed at the glyph size, centred in the slot on a line `midY` down. Work reads in
    /// `.secondary`; a status in its colour.
    func mark(_ symbol: String, tint: SymbolSlot.Tint = .secondary, midY: Double) -> PieceLayout.Decoration {
        .symbol(SymbolSlot(name: symbol, rect: slotRect(midY: midY), tint: tint, pointSize: glyph))
    }
}
