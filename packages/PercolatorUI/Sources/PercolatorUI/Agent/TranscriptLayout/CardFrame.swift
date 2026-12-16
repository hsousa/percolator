import CoreGraphics

/// THE card archetype as drawn (#1441, `TranscriptStyle.Card` at the context's body size): an Outlined frame (no fill, a
/// hairline at the card radius), a header band when the card has a header, rows inset by one card padding, each a line
/// (`LineGeometry`: same slot, glyph and gap as lines outside cards). Task, compaction and subagent cards lay out
/// through it. SwiftUI twin: `TranscriptCard`.
struct CardFrame: Equatable {
    let card: TranscriptStyle.Card
    let line: LineGeometry

    init(context: TranscriptLayoutContext) {
        card = context.rowStyle.card
        line = LineGeometry(context: context)
    }

    /// The inset of every row (and the header) from the frame.
    var padding: Double { Double(card.padding) }

    /// Where a card row's text starts, from the frame's leading edge.
    var textX: Double { padding + line.textX }

    /// A card that hugs its rows: `natural` (its widest row, padding excluded) plus the padding, between the card's min
    /// and max, never past `column`.
    func hugging(natural: Double, column: Double) -> Double {
        min(column, max(Double(card.minWidth), min(Double(card.maxWidth), (natural + 2 * padding).rounded(.up))))
    }

    /// The band's height over a header `headerHeight` tall: the header inset by the padding above and below.
    func bandHeight(header headerHeight: Double) -> Double { headerHeight + 2 * padding }

    /// The card's backdrops for a frame `box`: its band over the top `band` points (none: a card without a header),
    /// clipped to the frame, then the hairline.
    func backdrops(box: CGRect, band: Double?) -> [RowLayout.Backdrop] {
        var out: [RowLayout.Backdrop] = []
        if let band {
            var fill = RowLayout.Backdrop(rect: CGRect(x: box.minX, y: box.minY, width: box.width, height: band),
                                          radius: Double(card.cornerRadius), kind: .fill(.label(opacity: card.bandOpacity)))
            fill.clip = box
            out.append(fill)
        }
        out.append(.init(rect: box, radius: Double(card.cornerRadius), kind: .border(.label(opacity: card.hairlineOpacity))))
        return out
    }
}
