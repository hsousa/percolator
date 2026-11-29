import PercolatorClient
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// The names in `Providers.xcassets`. A provider's `icon` outside this list draws its letter symbol instead.
public enum ProviderAssets {
    public static let names = ["claude", "codex"]
    public static func contains(_ name: String) -> Bool { names.contains(name) }

    /// A bundled mark's brand colour (sRGB), where the mark draws in colour (the composer's settings chip and menu); nil:
    /// a monochrome mark (Codex), which keeps the surrounding style.
    static func tint(_ name: String?) -> (red: Double, green: Double, blue: Double)? {
        switch name {
        case "claude": (0.851, 0.467, 0.341) // #D97757
        default: nil
        }
    }

    static func tintColor(for icon: ProviderIcon) -> Color? {
        guard case .asset(let name) = ProviderMark.drawing(for: icon), let rgb = tint(name) else { return nil }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// A provider's mark: its template image tinted by the surrounding foreground style (or its brand colour when `tinted`),
/// else the letter symbol. A fixed square (14 pt unless given), so showing or hiding it never shifts the name.
/// Decorative: the provider's name carries the label.
public struct ProviderMark: View {
    public static let size: CGFloat = 14
    private let icon: ProviderIcon
    private let side: CGFloat
    private let tinted: Bool

    public init(icon: ProviderIcon, size: CGFloat = ProviderMark.size, tinted: Bool = false) {
        self.icon = icon
        side = size
        self.tinted = tinted
    }

    /// What gets drawn: the bundled template image when the provider names one the catalog has, else its letter symbol.
    enum Drawing: Equatable {
        case asset(String)
        case symbol(String)
    }

    nonisolated static func drawing(for icon: ProviderIcon) -> Drawing {
        if let name = icon.assetName, ProviderAssets.contains(name) { return .asset(name) }
        return .symbol(icon.symbol)
    }

    @ViewBuilder public var body: some View {
        let mark = image(Self.drawing(for: icon)).scaledToFit()
            .frame(width: side, height: side)
            .accessibilityHidden(true)
        // Inherits the surrounding foreground style unless tinted with a brand colour.
        if tinted, let tint = ProviderAssets.tintColor(for: icon) {
            mark.foregroundStyle(tint)
        } else {
            mark
        }
    }

    private func image(_ drawing: Drawing) -> Image {
        switch drawing {
        case .asset(let name): Image(name, bundle: .module).renderingMode(.template).resizable()
        case .symbol(let symbol): Image(systemName: symbol).resizable()
        }
    }
}

extension ProviderMark {
    /// The mark as an image a menu or popup label draws at the mark's size: those labels ignore `.frame` and draw a
    /// SwiftUI image at its natural size, but honour an `NSImage`'s own size. A template image for a bundled asset, else
    /// the letter symbol at the same size; nil off macOS.
    public static func menuImage(for icon: ProviderIcon) -> Image? {
        #if canImport(AppKit)
        return menuNSImage(for: icon).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }

    #if canImport(AppKit)
    /// `menuImage` as the `NSImage` an `NSMenuItem` takes; `tinted`: in the mark's brand colour (no longer a template)
    /// when it has one.
    static func menuNSImage(for icon: ProviderIcon, tinted: Bool = false) -> NSImage? {
        let size = NSSize(width: Self.size, height: Self.size)
        let image: NSImage?
        switch drawing(for: icon) {
        case .asset(let name): image = Bundle.module.image(forResource: NSImage.Name(name))?.copy() as? NSImage
        case .symbol(let symbol): image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.copy() as? NSImage
        }
        image?.size = size
        image?.isTemplate = true
        guard tinted, let image, let tint = ProviderAssets.tintColor(for: icon) else { return image }
        let color = NSColor(tint)
        return NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
    #endif
}

/// `<mark> Name`, for pickers and headers.
public struct ProviderLabel: View {
    private let name: String
    private let icon: ProviderIcon

    public init(name: String, icon: ProviderIcon) {
        self.name = name
        self.icon = icon
    }

    public var body: some View {
        Label { Text(verbatim: name) } icon: { ProviderMark(icon: icon) }
    }
}
