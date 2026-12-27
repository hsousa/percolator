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
        /// `Color.brand`: the activity line's bubbles and word (#654).
        case brand
    }

    let resolve: (Colour) -> CGColor

    func callAsFunction(_ colour: Colour) -> CGColor { resolve(colour) }

    /// SwiftUI's `color.opacity(factor)` on a resolved colour: its own alpha times `factor` (#813: never a replaced
    /// alpha, the label colours are translucent).
    static func opacity(_ color: CGColor, _ factor: Double) -> CGColor {
        color.copy(alpha: color.alpha * factor) ?? color
    }

    /// The system colour a palette colour is, by meaning (#984): each platform maps `Base` to its own dynamic colour
    /// (NSColor, UIColor) and applies `opacity` the SwiftUI way (multiplied), so both apps paint the same roles.
    struct Spec: Hashable, Sendable {
        enum Base: Hashable, Sendable {
            case label, secondaryLabel, tertiaryLabel, quaternaryLabel, separator, secondarySystemFill
            case red, orange, green, accent
            /// The text selection's highlight, emphasized (the row has focus in the key window) or not.
            case selection(emphasized: Bool)
            /// `SyntaxPalette`'s colours, light and dark.
            case syntax(AppearanceColor)
            /// The asset catalog's `Color.diffAdded` / `.diffRemoved`.
            case diffAdded, diffRemoved
            /// The asset catalog's `Color.statusWaitingText`.
            case waitingText
            /// The asset catalog's `Color.brand`.
            case brand
        }

        var base: Base
        var opacity = 1.0
    }

    static func spec(_ colour: Colour) -> Spec {
        switch colour {
        case .text(let role): spec(role)
        case .tint(let tint): Spec(base: base(tint))
        case .fill(let style): spec(style)
        case .rule: Spec(base: .separator)
        case .bubble: spec(PieceLayout.FillStyle.bubble)
        case .chip: Spec(base: .label, opacity: ChipRects.opacity)
        case .token: Spec(base: .label, opacity: PromptTokenRuns.chipBackgroundOpacity)
        case .quoteBar: Spec(base: .secondaryLabel, opacity: 0.5)
        case .thoughtBar, .imagePlaceholder: Spec(base: .quaternaryLabel)
        case .selection(let emphasized): Spec(base: .selection(emphasized: emphasized))
        case .brand: Spec(base: .brand)
        }
    }

    private static func base(_ tint: SymbolSlot.Tint) -> Spec.Base {
        switch tint {
        case .primary: .label
        case .secondary: .secondaryLabel
        case .tertiary: .tertiaryLabel
        // `Color.statusError` / `.statusWaiting` / `.statusSuccess`.
        case .error: .red
        case .waiting: .orange
        case .success: .green
        case .accent: .accent
        }
    }

    private static func spec(_ role: TextRole) -> Spec {
        switch role {
        case .primary, .code: Spec(base: .label)
        case .secondary: Spec(base: .secondaryLabel)
        // SwiftUI `Text` links draw in the tint: the accent colour.
        case .link: Spec(base: .accent)
        // `Color.statusError`.
        case .error: Spec(base: .red)
        case .keyword: Spec(base: .syntax(SyntaxPalette.keyword))
        case .string: Spec(base: .syntax(SyntaxPalette.string))
        case .comment: Spec(base: .syntax(SyntaxPalette.comment))
        case .number: Spec(base: .syntax(SyntaxPalette.number))
        case .function: Spec(base: .syntax(SyntaxPalette.function))
        case .type: Spec(base: .syntax(SyntaxPalette.type))
        case .property: Spec(base: .syntax(SyntaxPalette.property))
        case .added: Spec(base: .diffAdded)
        case .removed: Spec(base: .diffRemoved)
        case .waiting: Spec(base: .waitingText)
        }
    }

    private static func spec(_ style: PieceLayout.FillStyle) -> Spec {
        switch style {
        // SwiftUI's `.quaternary` shape style.
        case .quaternary: Spec(base: .quaternaryLabel)
        case .quaternaryHalf: Spec(base: .quaternaryLabel, opacity: 0.5)
        // `Color.statusWaiting`, washed.
        // `Color.diffAdded` / `.diffRemoved` at `DiffMarks.washOpacity`.
        case .diffAdded: Spec(base: .diffAdded, opacity: DiffMarks.washOpacity)
        case .diffRemoved: Spec(base: .diffRemoved, opacity: DiffMarks.washOpacity)
        // `SyntaxPalette.fill`.
        case .code: Spec(base: .syntax(SyntaxPalette.fill))
        // `Color.primary.opacity(_:)`: a card's hairline and header band.
        case .label(let opacity): Spec(base: .label, opacity: opacity)
        case .accent: Spec(base: .accent)
        case .bubble: Spec(base: .secondarySystemFill)
        }
    }
}
