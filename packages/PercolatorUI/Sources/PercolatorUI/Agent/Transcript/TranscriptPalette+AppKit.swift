#if os(macOS)
import AppKit
import SwiftUI

extension TranscriptPalette {
    /// The Mac's colours (#983), as the SwiftUI rows draw them: resolved in the current drawing appearance (a view's
    /// `draw`), else in `appearance`.
    static func appKit(in appearance: NSAppearance? = nil) -> TranscriptPalette {
        TranscriptPalette { colour in
            let color = AppKitTranscriptColours.color(colour)
            guard let appearance else { return color.cgColor }
            var resolved: CGColor?
            appearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
            return resolved ?? color.cgColor
        }
    }
}

/// The palette's colours as dynamic `NSColor`s (they resolve per appearance when asked for their `cgColor`).
enum AppKitTranscriptColours {
    static func color(_ colour: TranscriptPalette.Colour) -> NSColor {
        switch colour {
        case .text(let role): color(role)
        case .tint(let tint): color(tint)
        case .fill(let style): color(style)
        case .rule: .separatorColor
        case .bubble: .secondarySystemFill
        case .chip: chip
        case .token: token
        case .quoteBar: quoteBar
        case .thoughtBar, .imagePlaceholder: .quaternaryLabelColor
        case .selection(let emphasized):
            emphasized ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
        }
    }

    static let chip = opacity(.labelColor, ChipRects.opacity)
    static let quoteBar = opacity(.secondaryLabelColor, 0.5)
    static let token = opacity(.labelColor, PromptTokenRuns.chipBackgroundOpacity)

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

/// The Mac's symbols, marks and unavailable-image note (#983), drawn with `NSImage` in the current graphics context.
struct AppKitTranscriptSymbols: TranscriptSymbols {
    func drawSymbol(_ name: String, size: Double, tint: SymbolSlot.Tint, centredIn rect: CGRect, in context: CGContext) {
        guard let image = Self.symbol(name, size: size, color: AppKitTranscriptColours.color(tint)) else { return }
        let imageSize = image.size
        image.draw(in: CGRect(x: rect.midX - imageSize.width / 2, y: rect.midY - imageSize.height / 2,
                              width: imageSize.width, height: imageSize.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func drawMark(_ mark: Languages.Mark, in rect: CGRect, context: CGContext) {
        let image: NSImage?
        switch mark {
        case .asset(let name):
            image = Self.markImage(name)
        case .symbol(let name):
            image = Self.symbol(name, size: rect.height, color: .secondaryLabelColor)
        }
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
                              height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func drawImageUnavailable(in rect: CGRect, height: Double, context: CGContext) {
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let midY = rect.minY + height / 2
        var x = rect.minX
        if let symbol = Self.symbol("photo.badge.exclamationmark", size: font.pointSize, color: .secondaryLabelColor) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height), from: .zero,
                        operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += size.width + Double(Spacing.s)
        }
        let text = NSAttributedString(string: String(localized: "Image unavailable", bundle: .module),
                                      attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        text.draw(at: CGPoint(x: x, y: midY - text.size().height / 2))
    }

    /// Configured symbols, made once per name, size and colour (palette colours resolve when drawn, per appearance).
    @MainActor static var symbols: [String: NSImage] = [:]

    @MainActor static func symbol(_ name: String, size: Double, color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        // The colour too: one symbol shows in several tints (a failed footer's red, a warning notice's orange).
        let key = "\(name)|\(size)|\(color)|\(weight.rawValue)"
        if let hit = symbols[key] { return hit }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        else { return nil }
        // Tinted monochrome, not palette: a palette colours every layer alike, so a filled warning triangle lost its "!".
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        symbols[key] = image
        return image
    }

    /// A language logo, a template one tinted secondary; made once per name.
    @MainActor static func markImage(_ name: String) -> NSImage? {
        let key = "mark|\(name)"
        if let hit = symbols[key] { return hit }
        let image = CodeLanguageMark.bundledImage(name).map { $0.isTemplate ? tinted($0, .secondaryLabelColor) : $0 }
        symbols[key] = image
        return image
    }

    /// A template image in `color` (resolved when drawn: one image serves both appearances).
    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
#endif
