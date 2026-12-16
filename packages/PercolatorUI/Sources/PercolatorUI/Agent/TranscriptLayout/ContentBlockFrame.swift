import CoreGraphics

/// THE content block archetype as drawn (#1443, `TranscriptStyle.ContentBlock`): the code fill (`SyntaxPalette.fill`)
/// under a hairline at the block radius. Code blocks, tables, diffs, tool output, raw JSON tiles and the generated-image
/// placeholder frame through it. SwiftUI twin: `transcriptContentBlock()`.
struct ContentBlockFrame: Equatable {
    let block: TranscriptStyle.ContentBlock

    init(context: TranscriptLayoutContext) {
        block = context.rowStyle.contentBlock
    }

    var radius: Double { Double(block.cornerRadius) }

    /// The outline: the label colour at the hairline opacity.
    var hairline: PieceLayout.FillStyle { .label(opacity: block.hairlineOpacity) }

    /// A piece's block fill over `rect`: first in its decorations, under everything.
    func fill(_ rect: CGRect) -> PieceLayout.Decoration { .fill(rect, radius: radius, .code) }

    /// A piece's block hairline round `rect`: last in its decorations, over everything.
    func border(_ rect: CGRect) -> PieceLayout.Decoration { .border(rect, radius: radius, hairline) }

    /// A row's block frame over `rect` (the fill, then the hairline); `clipsPieces`: the pieces inside are cut to it.
    func backdrops(_ rect: CGRect, clipsPieces: Bool = false) -> [RowLayout.Backdrop] {
        [.init(rect: rect, radius: radius, kind: .fill(.code)),
         .init(rect: rect, radius: radius, kind: .border(hairline), clipsPieces: clipsPieces)]
    }
}
