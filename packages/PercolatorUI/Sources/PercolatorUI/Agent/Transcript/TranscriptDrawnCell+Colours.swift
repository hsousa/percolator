#if os(macOS)
import AppKit
import SwiftUI

/// A drawn cell's colours, as the SwiftUI cells draw them: resolved at draw time (a layout holds none, ADR 0014).
extension TranscriptDrawnCell {

    /// `InlineFileImage`'s rounding.
    static let imageCornerRadius = 8.0
    /// Inline code chips: `ProseRenderer`'s primary at `ChipRects.opacity`.
    static let chipColor = opacity(.labelColor, ChipRects.opacity)
    /// `ProseRowView`'s quote bar: secondary at half.
    static let quoteBarColor = opacity(.secondaryLabelColor, 0.5)
    /// `Divider`.
    static var ruleColor: NSColor { .separatorColor }
    /// `PromptBlock`'s `.fill.secondary`.
    static var bubbleColor: NSColor { .secondarySystemFill }
    /// `PromptTokenRuns.chipBackground`.
    static let tokenColor = opacity(.labelColor, PromptTokenRuns.chipBackgroundOpacity)

    static func color(_ tint: SymbolSlot.Tint) -> NSColor {
        switch tint {
        case .primary: .labelColor
        case .secondary: .secondaryLabelColor
        case .tertiary: .tertiaryLabelColor
        // `Color.statusError` / `.statusWaiting` / `.statusSuccess`.
        case .error: .systemRed
        case .waiting: .systemOrange
        case .success: .systemGreen
        case .accent: .controlAccentColor
        }
    }
    /// `ThinkingLine`'s bar (`.quaternary`).
    static var thoughtBarColor: NSColor { .quaternaryLabelColor }

    static func color(_ role: TextRole) -> NSColor {
        switch role {
        case .primary, .code: .labelColor
        case .secondary: .secondaryLabelColor
        // SwiftUI `Text` links draw in the tint: the accent colour.
        case .link: .controlAccentColor
        // `Color.statusError`.
        case .error: .systemRed
        case .keyword: syntaxColors.keyword
        case .string: syntaxColors.string
        case .comment: syntaxColors.comment
        case .number: syntaxColors.number
        case .function: syntaxColors.function
        case .type: syntaxColors.type
        case .property: syntaxColors.property
        case .added: diffAddedText
        case .removed: diffRemovedText
        }
    }

    static func color(_ style: PieceLayout.FillStyle) -> NSColor {
        switch style {
        // SwiftUI's `.quaternary` shape style.
        case .quaternary: .quaternaryLabelColor
        case .quaternaryHalf: quaternaryHalf
        case .diffAdded: diffAddedWash
        case .diffRemoved: diffRemovedWash
        // `SyntaxPalette.fill`.
        case .code: codeFill
        }
    }

    private static let quaternaryHalf = opacity(.quaternaryLabelColor, 0.5)
    /// `Color.diffAdded` / `.diffRemoved` (the asset catalog's) at `DiffLayout.washOpacity`.
    private static let diffAddedWash = opacity(NSColor(Color.diffAdded), DiffLayout.washOpacity)
    private static let diffRemovedWash = opacity(NSColor(Color.diffRemoved), DiffLayout.washOpacity)
    private static let diffAddedText = NSColor(Color.diffAdded)
    private static let diffRemovedText = NSColor(Color.diffRemoved)

    /// SwiftUI's `color.opacity(factor)`: the colour's own alpha times `factor`, per appearance (#813). Never
    /// `withAlphaComponent`: it replaces the alpha, and the label colours are translucent (quaternary 0.1 at "half" drew
    /// at 0.5, a mid-grey block).
    static func opacity(_ color: NSColor, _ factor: Double) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(cgColor: color.cgColor) ?? color
            }
            return resolved.withAlphaComponent(resolved.alphaComponent * factor)
        }
    }

    private static let codeFill = dynamic(SyntaxPalette.fill)

    /// `SyntaxPalette` as dynamic colours, made once.
    private static let syntaxColors = (
        keyword: dynamic(SyntaxPalette.keyword), string: dynamic(SyntaxPalette.string),
        comment: dynamic(SyntaxPalette.comment), number: dynamic(SyntaxPalette.number),
        function: dynamic(SyntaxPalette.function), type: dynamic(SyntaxPalette.type),
        property: dynamic(SyntaxPalette.property)
    )

    private static func dynamic(_ color: AppearanceColor) -> NSColor {
        func make(_ rgb: RGB) -> NSColor {
            NSColor(srgbRed: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255, alpha: 1)
        }
        let light = make(color.light), dark = make(color.dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}
#endif
