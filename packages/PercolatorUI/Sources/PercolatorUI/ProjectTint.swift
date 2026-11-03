import PercolatorProtocol
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// A project's tint as a colour. The daemon stores `#RRGGBB`; this makes the light-mode colour from it and a lightened copy
/// for dark mode (the design system's "lighter variant for dark"), so the tint keeps its contrast on both backgrounds.
public enum ProjectTint {
    public struct Preset: Equatable, Sendable {
        public let name: LocalizedStringResource
        public let hex: String
    }

    public static let presets: [Preset] = [
        Preset(name: LocalizedStringResource("Crimson", bundle: #bundle), hex: "#B3122E"),
        Preset(name: LocalizedStringResource("Orange", bundle: #bundle), hex: "#E8590C"),
        Preset(name: LocalizedStringResource("Amber", bundle: #bundle), hex: "#F59F00"),
        Preset(name: LocalizedStringResource("Green", bundle: #bundle), hex: "#2F9E44"),
        Preset(name: LocalizedStringResource("Teal", bundle: #bundle), hex: "#0CA678"),
        Preset(name: LocalizedStringResource("Blue", bundle: #bundle), hex: "#1C7ED6"),
        Preset(name: LocalizedStringResource("Indigo", bundle: #bundle), hex: "#4263EB"),
        Preset(name: LocalizedStringResource("Violet", bundle: #bundle), hex: "#7048E8"),
        Preset(name: LocalizedStringResource("Pink", bundle: #bundle), hex: "#D6336C"),
        Preset(name: LocalizedStringResource("Graphite", bundle: #bundle), hex: "#495057"),
    ]

    /// Each component moved a quarter of the way to full intensity.
    public static func darkVariant(red: Double, green: Double, blue: Double) -> (red: Double, green: Double, blue: Double) {
        func lighten(_ value: Double) -> Double { min(1, value + (1 - value) * 0.25) }
        return (lighten(red), lighten(green), lighten(blue))
    }

    /// The colour of a project's sidebar icon for `hex`: the system accent colour for nil or anything that isn't `#RRGGBB`.
    public static func color(hex: String?) -> Color {
        guard let hex, let light = TintHex.components(hex) else { return .accentColor }
        let dark = darkVariant(red: light.red, green: light.green, blue: light.blue)
        return adaptive(light: light, dark: dark)
    }

    /// The project has no tint of its own (nil or anything that isn't `#RRGGBB`): it shows the default colour.
    public static func isDefault(_ hex: String?) -> Bool {
        hex.flatMap(TintHex.components) == nil
    }

    /// The tint a client shows for a project's settings (`Project.settings`): a repo layer's value (any colour, the
    /// crimson preset included), else the inherited global one unless it is just `TintHex.builtInDefault`; nil = Default.
    public static func shown(_ settings: ProjectSettings?) -> String? {
        guard let entry = settings?[.tint] else { return nil }
        if let layered = entry.layered?.stringValue { return layered }
        guard let inherited = entry.inherited?.stringValue, inherited.uppercased() != TintHex.builtInDefault else { return nil }
        return inherited
    }

    /// `hex` as a plain sRGB colour (no dark variant) for a `ColorPicker` to start from: the colour in effect, so the
    /// default (system accent) colour for nil or anything that isn't `#RRGGBB`. Round-trips through `hex(from:)`.
    public static func pickerColor(hex: String?) -> Color {
        let effective = isDefault(hex) ? self.hex(from: .accentColor) : hex
        let rgb = effective.flatMap(TintHex.components) ?? (0, 0, 0)
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    /// `color` as `#RRGGBB` in sRGB (what a `ColorPicker` returns), nil when it can't be converted.
    public static func hex(from color: Color) -> String? {
        #if canImport(AppKit)
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let (red, green, blue) = (converted.redComponent, converted.greenComponent, converted.blueComponent)
        #else
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        #endif
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    private typealias RGB = (red: Double, green: Double, blue: Double)

    private static func adaptive(light: RGB, dark: RGB) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
        #endif
    }
}
