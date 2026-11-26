import CoreGraphics

/// Every colour a drawn transcript row paints, by meaning (#983), resolved to a `CGColor` when drawn: a layout holds no
/// colour, so an appearance change lays nothing out (ADR 0014). Each host resolves them (macOS: `.appKit`, the SwiftUI
/// rows' colours; iOS: #984).
struct TranscriptPalette {
    enum Colour: Equatable, Sendable {
        case text(TextRole)
        case tint(SymbolSlot.Tint)
        case fill(PieceLayout.FillStyle)
        /// `Divider`.
        case rule
        /// `PromptBlock`'s `.fill.secondary`.
        case bubble
        /// Inline code chips: primary at `ChipRects.opacity`.
        case chip
        /// `PromptTokenRuns.chipBackground`.
        case token
        /// `ProseRowView`'s quote bar: secondary at half.
        case quoteBar
        /// `ThinkingLine`'s bar (`.quaternary`).
        case thoughtBar
        /// A file image's card while its thumbnail loads (`.quaternary`).
        case imagePlaceholder
        /// The text selection's highlight; `emphasized`: the row has focus in the key window.
        case selection(emphasized: Bool)
    }

    let resolve: (Colour) -> CGColor

    func callAsFunction(_ colour: Colour) -> CGColor { resolve(colour) }

    /// SwiftUI's `color.opacity(factor)` on a resolved colour: its own alpha times `factor` (#813: never a replaced
    /// alpha, the label colours are translucent).
    static func opacity(_ color: CGColor, _ factor: Double) -> CGColor {
        color.copy(alpha: color.alpha * factor) ?? color
    }
}
