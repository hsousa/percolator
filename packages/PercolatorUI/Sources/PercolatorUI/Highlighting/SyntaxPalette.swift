import Foundation
import SwiftUI

/// An sRGB colour as 8-bit components, so contrast is computed without a colour space.
struct RGB: Hashable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(_ hex: UInt32) {
        red = UInt8((hex >> 16) & 0xFF)
        green = UInt8((hex >> 8) & 0xFF)
        blue = UInt8(hex & 0xFF)
    }

    var unit: UnitRGB { (Double(red) / 255, Double(green) / 255, Double(blue) / 255) }

    /// WCAG 2 relative luminance.
    var luminance: Double {
        func linear(_ component: UInt8) -> Double {
            let value = Double(component) / 255
            return value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1...21.
    static func contrast(_ first: RGB, _ second: RGB) -> Double {
        let (high, low) = (max(first.luminance, second.luminance), min(first.luminance, second.luminance))
        return (high + 0.05) / (low + 0.05)
    }
}

/// One colour per appearance.
struct AppearanceColor: Hashable, Sendable {
    let light: RGB
    let dark: RGB
    /// Built once: a dynamic colour made per use compares unequal to the last one, so highlighted text from the cache
    /// would never equal a fresh highlight.
    let color: Color

    init(light: UInt32, dark: UInt32) {
        self.light = RGB(light)
        self.dark = RGB(dark)
        color = Color.appearance(light: self.light.unit, dark: self.dark.unit)
    }

    func value(dark isDark: Bool) -> RGB { isDark ? dark : light }

    static func == (lhs: AppearanceColor, rhs: AppearanceColor) -> Bool { lhs.light == rhs.light && lhs.dark == rhs.dark }

    func hash(into hasher: inout Hasher) {
        hasher.combine(light)
        hasher.combine(dark)
    }
}

/// Code colours (#660): fixed per appearance, each at least `minimumContrast` against the code block `fill` (system
/// colours fell to 2-3.6:1 there), strings green so they never read as an error.
enum SyntaxPalette {
    static let minimumContrast = 4.5

    static let fill = AppearanceColor(light: 0xF6F6F8, dark: 0x2A2A2D)

    static let keyword = AppearanceColor(light: 0x9B2393, dark: 0xF28BD8)
    static let string = AppearanceColor(light: 0x1A7F37, dark: 0x7DCF8B)
    static let number = AppearanceColor(light: 0x953800, dark: 0xE5A46B)
    static let function = AppearanceColor(light: 0x0550AE, dark: 0x7AB4FF)
    static let type = AppearanceColor(light: 0x1B6C80, dark: 0x6FC9D9)
    static let property = AppearanceColor(light: 0x3A5A78, dark: 0xA9C1DB)
    static let comment = AppearanceColor(light: 0x6E6E73, dark: 0x9A9AA0)

    /// Every foreground colour, for the contrast check.
    static let foregrounds: [AppearanceColor] = [keyword, string, number, function, type, property, comment]
}
