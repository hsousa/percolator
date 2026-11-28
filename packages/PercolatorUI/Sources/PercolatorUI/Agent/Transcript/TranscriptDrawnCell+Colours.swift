#if os(macOS)
import AppKit

/// A drawn cell's colours: the palette's (`TranscriptPalette.appKit`, `AppKitTranscriptColours`), by their old names.
extension TranscriptDrawnCell {
    static var chipColor: NSColor { AppKitTranscriptColours.color(.chip) }
    static var quoteBarColor: NSColor { AppKitTranscriptColours.color(.quoteBar) }
    static var ruleColor: NSColor { AppKitTranscriptColours.color(.rule) }
    static var tokenColor: NSColor { AppKitTranscriptColours.color(.token) }
    static var thoughtBarColor: NSColor { AppKitTranscriptColours.color(.thoughtBar) }

    static func color(_ role: TextRole) -> NSColor { AppKitTranscriptColours.color(.text(role)) }
    static func color(_ style: PieceLayout.FillStyle) -> NSColor { AppKitTranscriptColours.color(.fill(style)) }

    /// Where the layout's x = 0 falls in a cell `width` wide (`TranscriptRowPainter.contentX`).
    static func contentX(width: Double) -> Double { TranscriptRowPainter.contentX(width: width) }
}
#endif
