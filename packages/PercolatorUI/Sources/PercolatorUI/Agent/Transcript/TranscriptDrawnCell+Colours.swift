#if os(macOS)
import AppKit
import SwiftUI

/// A drawn cell's colours, as the SwiftUI cells draw them: resolved at draw time (a layout holds none, ADR 0014).
extension TranscriptDrawnCell {

    /// `InlineFileImage`'s rounding.
    static let imageCornerRadius = 8.0
    /// Inline code chips: `ProseRenderer`'s primary at `ChipRects.opacity`.
    static var chipColor: NSColor { NSColor.labelColor.withAlphaComponent(ChipRects.opacity) }
    /// `ProseRowView`'s quote bar: secondary at half.
    static var quoteBarColor: NSColor { NSColor.secondaryLabelColor.withAlphaComponent(0.5) }
    /// `Divider`.
    static var ruleColor: NSColor { .separatorColor }
    /// `PromptBlock`'s `.fill.secondary`.
    static var bubbleColor: NSColor { .secondarySystemFill }
    /// `PromptTokenRuns.chipBackground`.
    static var tokenColor: NSColor { NSColor.labelColor.withAlphaComponent(PromptTokenRuns.chipBackgroundOpacity) }

    static func color(_ tint: SymbolSlot.Tint) -> NSColor {
        switch tint {
        case .primary: .labelColor
        case .secondary: .secondaryLabelColor
        case .tertiary: .tertiaryLabelColor
        // `Color.statusError` / `.statusWaiting`.
        case .error: .systemRed
        case .waiting: .systemOrange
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
        }
    }

    static func color(_ style: PieceLayout.FillStyle) -> NSColor {
        switch style {
        // SwiftUI's `.quaternary` shape style.
        case .quaternary: .quaternaryLabelColor
        case .quaternaryHalf: NSColor.quaternaryLabelColor.withAlphaComponent(0.5)
        case .diffAdded: diffAdded.withAlphaComponent(DiffLayout.washOpacity)
        case .diffRemoved: diffRemoved.withAlphaComponent(DiffLayout.washOpacity)
        // `SyntaxPalette.fill`.
        case .code: codeFill
        }
    }

    /// `Color.diffAdded` / `.diffRemoved` (the asset catalog's).
    private static let diffAdded = NSColor(Color.diffAdded)
    private static let diffRemoved = NSColor(Color.diffRemoved)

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
