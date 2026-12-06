#if os(iOS)
import Synchronization
import SwiftUI
import UIKit

extension TranscriptPalette {
    /// The iOS colours (#984): the shared roles (`TranscriptPalette.spec`) as UIKit's dynamic colours, resolved in
    /// `traits` (the cell's: light/dark, contrast).
    static func uiKit(traits: UITraitCollection) -> TranscriptPalette {
        TranscriptPalette { UIKitTranscriptColours.color($0).resolvedColor(with: traits).cgColor }
    }
}

/// The palette's colours as dynamic `UIColor`s, each made once.
enum UIKitTranscriptColours {
    static func color(_ colour: TranscriptPalette.Colour) -> UIColor { color(TranscriptPalette.spec(colour)) }

    static func color(_ spec: TranscriptPalette.Spec) -> UIColor {
        if let hit = made.withLock({ $0[spec] }) { return hit }
        let base = color(spec.base)
        let color = spec.opacity == 1 ? base : opacity(base, spec.opacity)
        made.withLock { $0[spec] = color }
        return color
    }

    private static let made = Mutex<[TranscriptPalette.Spec: UIColor]>([:])

    private static func color(_ base: TranscriptPalette.Spec.Base) -> UIColor {
        switch base {
        case .label: .label
        case .secondaryLabel: .secondaryLabel
        case .tertiaryLabel: .tertiaryLabel
        case .quaternaryLabel: .quaternaryLabel
        case .separator: .separator
        case .secondarySystemFill: .secondarySystemFill
        case .red: .systemRed
        case .orange: .systemOrange
        case .green: .systemGreen
        case .accent: .tintColor
        // iOS selects no drawn text yet (#643 G): the tint's highlight, as a text view's.
        case .selection(let emphasized): opacity(.tintColor, emphasized ? 0.3 : 0.15)
        case .syntax(let color): dynamic(color)
        case .diffAdded: UIColor(Color.diffAdded)
        case .diffRemoved: UIColor(Color.diffRemoved)
        case .waitingText: UIColor(Color.statusWaitingText)
        case .brand: UIColor(Color.brand)
        }
    }

    /// SwiftUI's `color.opacity(factor)`: the resolved colour's own alpha times `factor` (#813), never replaced.
    static func opacity(_ color: UIColor, _ factor: Double) -> UIColor {
        UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            return resolved.withAlphaComponent(resolved.cgColor.alpha * factor)
        }
    }

    private static func dynamic(_ color: AppearanceColor) -> UIColor {
        func make(_ rgb: RGB) -> UIColor {
            UIColor(red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255, alpha: 1)
        }
        let light = make(color.light), dark = make(color.dark)
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

/// The iOS symbols, marks and unavailable-image note (#984), drawn with `UIImage` into the row's context (UIKit's is
/// already top-left, as the painter's).
struct UIKitTranscriptSymbols: TranscriptSymbols {
    let traits: UITraitCollection

    func drawSymbol(_ name: String, size: Double, tint: SymbolSlot.Tint, centredIn rect: CGRect, in context: CGContext) {
        guard let image = Self.symbol(name, size: size) else { return }
        let color = UIKitTranscriptColours.color(.tint(tint)).resolvedColor(with: traits)
        draw(image.withTintColor(color, renderingMode: .alwaysOriginal), centredIn: rect, fitting: false, in: context)
    }

    func drawMark(_ mark: Languages.Mark, in rect: CGRect, context: CGContext) {
        let image: UIImage?
        switch mark {
        case .asset(let name):
            image = CodeLanguageMark.bundledImage(name).map { image in
                image.renderingMode == .alwaysTemplate
                    ? image.withTintColor(UIColor.secondaryLabel.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
                    : image
            }
        case .symbol(let name):
            image = Self.symbol(name, size: rect.height)?
                .withTintColor(UIColor.secondaryLabel.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
        }
        guard let image else { return }
        draw(image, centredIn: rect, fitting: true, in: context)
    }

    func drawImageUnavailable(in rect: CGRect, height: Double, context: CGContext) {
        let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
        let color = UIColor.secondaryLabel.resolvedColor(with: traits)
        let midY = rect.minY + height / 2
        var x = rect.minX
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        if let symbol = Self.symbol("photo.badge.exclamationmark", size: font.pointSize)?.withTintColor(color, renderingMode: .alwaysOriginal) {
            symbol.draw(in: CGRect(x: x, y: midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            x += symbol.size.width + Double(Spacing.s)
        }
        let text = NSAttributedString(string: String(localized: "Image unavailable", bundle: .module),
                                      attributes: [.font: font, .foregroundColor: color])
        text.draw(at: CGPoint(x: x, y: midY - text.size().height / 2))
    }

    private func draw(_ image: UIImage, centredIn rect: CGRect, fitting: Bool, in context: CGContext) {
        var size = image.size
        guard size.width > 0, size.height > 0 else { return }
        if fitting {
            let scale = min(rect.width / size.width, rect.height / size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// Configured symbols, made once per name, size and weight (tinted per draw: colours resolve per appearance).
    @MainActor static var symbols: [String: UIImage] = [:]

    @MainActor static func symbol(_ name: String, size: Double, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        let key = "\(name)|\(size)|\(weight.rawValue)"
        if let hit = symbols[key] { return hit }
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        symbols[key] = image
        return image
    }
}
#endif
