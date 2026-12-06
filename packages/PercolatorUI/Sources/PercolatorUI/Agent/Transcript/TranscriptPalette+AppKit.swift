#if os(macOS)
import AppKit
import Synchronization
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

/// The palette's colours as dynamic `NSColor`s (they resolve per appearance when asked for their `cgColor`), per the
/// shared `TranscriptPalette.spec` (#984: the iOS palette reads the same roles), each made once.
enum AppKitTranscriptColours {
    static func color(_ colour: TranscriptPalette.Colour) -> NSColor { color(TranscriptPalette.spec(colour)) }

    static func color(_ tint: SymbolSlot.Tint) -> NSColor { color(.tint(tint)) }

    static func color(_ spec: TranscriptPalette.Spec) -> NSColor {
        if let hit = made.withLock({ $0[spec] }) { return hit }
        let base = color(spec.base)
        let color = spec.opacity == 1 ? base : opacity(base, spec.opacity)
        made.withLock { $0[spec] = color }
        return color
    }

    private static let made = Mutex<[TranscriptPalette.Spec: NSColor]>([:])

    private static func color(_ base: TranscriptPalette.Spec.Base) -> NSColor {
        switch base {
        case .label: .labelColor
        case .secondaryLabel: .secondaryLabelColor
        case .tertiaryLabel: .tertiaryLabelColor
        case .quaternaryLabel: .quaternaryLabelColor
        case .separator: .separatorColor
        case .secondarySystemFill: .secondarySystemFill
        case .red: .systemRed
        case .orange: .systemOrange
        case .green: .systemGreen
        case .accent: .controlAccentColor
        case .selection(let emphasized):
            emphasized ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
        case .syntax(let color): dynamic(color)
        // The asset catalog's.
        case .diffAdded: NSColor(Color.diffAdded)
        case .diffRemoved: NSColor(Color.diffRemoved)
        case .waitingText: NSColor(Color.statusWaitingText)
        case .brand: NSColor(Color.brand)
        }
    }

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

    static func dynamic(_ color: AppearanceColor) -> NSColor {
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
