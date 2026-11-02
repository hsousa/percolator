import PercolatorClient
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// The names in `Providers.xcassets`. A provider's `icon` outside this list draws its letter symbol instead.
public enum ProviderAssets {
    public static let names = ["claude", "codex"]
    public static func contains(_ name: String) -> Bool { names.contains(name) }
}

/// A provider's mark: its template image tinted by the surrounding foreground style, else the letter symbol. A fixed
/// 14pt square, so showing or hiding it never shifts the name. Decorative: the provider's name carries the label.
/// `monochrome` (a selected sidebar row) draws it as a white template whatever the surrounding foreground style.
public struct ProviderMark: View {
    public static let size: CGFloat = 14
    private let icon: ProviderIcon
    private let monochrome: Bool

    public init(icon: ProviderIcon, monochrome: Bool = false) {
        self.icon = icon
        self.monochrome = monochrome
    }

    /// What gets drawn: the bundled template image when the provider names one the catalog has, else its letter symbol.
    enum Drawing: Equatable {
        case asset(String)
        case symbol(String)
    }

    /// The drawing and whether it is forced white (template rendering) instead of taking the foreground style.
    struct Rendering: Equatable {
        var drawing: Drawing
        var forcesWhite: Bool
    }

    nonisolated static func drawing(for icon: ProviderIcon) -> Drawing {
        if let name = icon.assetName, ProviderAssets.contains(name) { return .asset(name) }
        return .symbol(icon.symbol)
    }

    nonisolated static func rendering(for icon: ProviderIcon, monochrome: Bool) -> Rendering {
        Rendering(drawing: drawing(for: icon), forcesWhite: monochrome)
    }

    public var body: some View {
        let rendering = Self.rendering(for: icon, monochrome: monochrome)
        Group {
            // The plain mark must inherit the row's foreground style, which no explicit style here can stand for.
            if rendering.forcesWhite {
                image(rendering.drawing).scaledToFit().foregroundStyle(.white)
            } else {
                image(rendering.drawing).scaledToFit()
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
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
        let size = NSSize(width: Self.size, height: Self.size)
        let image: NSImage?
        switch drawing(for: icon) {
        case .asset(let name): image = Bundle.module.image(forResource: NSImage.Name(name))?.copy() as? NSImage
        case .symbol(let symbol): image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.copy() as? NSImage
        }
        guard let image else { return nil }
        image.size = size
        image.isTemplate = true
        return Image(nsImage: image)
        #else
        return nil
        #endif
    }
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
