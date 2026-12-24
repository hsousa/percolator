import PercolatorClient
import SwiftUI

/// A terminal's program icon (#1393), `size` points square: a logo on a rounded tile in its brand colour, an SF Symbol on
/// a neutral tile, an agent CLI's provider mark as it is drawn elsewhere (a monochrome one takes the surrounding style).
/// Decorative: the host names the program (`TabPresentation.programTitle`).
public struct ProgramIconView: View {
    private let icon: ProgramIcon
    private let size: CGFloat

    public init(icon: ProgramIcon, size: CGFloat) {
        self.icon = icon
        self.size = size
    }

    public var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        switch icon {
        case .agent(let icon):
            ProviderMark(icon: icon, size: size, tinted: true)
        case .logo(let logo):
            tile(logo.rgb) { ProgramLogoShape(logo: logo) }
        case .symbol(let name):
            tile(ProgramTile.neutral) { Image(systemName: name).resizable().scaledToFit() }
        }
    }

    private func tile(_ rgb: UInt32, @ViewBuilder glyph: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * ProgramTile.cornerFraction, style: .continuous)
        return ZStack {
            shape.fill(ProgramTile.color(rgb))
            if ProgramTile.needsEdge(rgb) { shape.strokeBorder(.primary.opacity(0.25), lineWidth: 0.5) }
            glyph()
                .foregroundStyle(ProgramTile.glyphIsLight(on: rgb) ? .white : .black)
                .frame(width: size * ProgramTile.glyphFraction, height: size * ProgramTile.glyphFraction)
        }
    }
}

/// The icon as one image (#1394), for a system menu's row: iOS menus draw an `Image` only, and tint it unless it keeps its
/// own colours. A view of its own, so it renders again only for another icon, appearance or scale.
public struct ProgramIconImage: View {
    private let icon: ProgramIcon
    private let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    public init(icon: ProgramIcon, size: CGFloat) {
        self.icon = icon
        self.size = size
    }

    public var body: some View {
        if let image = Self.render(icon, size: size, colorScheme: colorScheme, scale: displayScale) {
            Image(decorative: image, scale: displayScale).renderingMode(.original)
        } else {
            Image(systemName: "apple.terminal")
        }
    }

    static func render(_ icon: ProgramIcon, size: CGFloat, colorScheme: ColorScheme, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(
            content: ProgramIconView(icon: icon, size: size).foregroundStyle(.primary).environment(\.colorScheme, colorScheme))
        renderer.scale = scale
        return renderer.cgImage
    }
}

/// A program tile's look, pure.
enum ProgramTile {
    static let cornerFraction: CGFloat = 0.225
    static let glyphFraction: CGFloat = 0.68
    /// Behind an SF Symbol: a mid grey that reads on light and dark bars.
    static let neutral: UInt32 = 0x6E6E73

    static func color(_ rgb: UInt32) -> Color {
        let (red, green, blue) = components(rgb)
        return Color(.sRGB, red: red, green: green, blue: blue)
    }

    /// White reads on most brand colours; black takes over on the light ones.
    static func glyphIsLight(on rgb: UInt32) -> Bool { luminance(rgb) < 0.4 }

    /// A near-black or near-white tile would vanish into a dark or light bar.
    static func needsEdge(_ rgb: UInt32) -> Bool { !(0.03...0.8).contains(luminance(rgb)) }

    /// WCAG relative luminance.
    private static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let (red, green, blue) = components(rgb)
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private static func components(_ rgb: UInt32) -> (Double, Double, Double) {
        (Double(rgb >> 16 & 0xFF) / 255, Double(rgb >> 8 & 0xFF) / 255, Double(rgb & 0xFF) / 255)
    }
}

private struct ProgramLogoShape: Shape {
    let logo: ProgramLogo

    func path(in rect: CGRect) -> Path {
        ProgramLogoPath.path(of: logo).applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 24, y: rect.height / 24))
    }
}
