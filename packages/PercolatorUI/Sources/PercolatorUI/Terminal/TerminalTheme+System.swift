import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TerminalTheme.Scheme {
    public init(_ colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }
}

extension TerminalTheme {
    /// The system's text colours in `scheme` (macOS `textColor`/`textBackgroundColor`, iOS `label`/`systemBackground`),
    /// their high-contrast variants under Increase Contrast: the look the terminal had before themes, fixed per
    /// appearance so its answers to programs match what it draws. Resolved once per appearance (SwiftUI asks on every
    /// update). Main actor: UIKit resolves trait-dependent colours there.
    @MainActor
    public static func system(_ scheme: Scheme, increasedContrast: Bool = false) -> TerminalTheme {
        switch (scheme, increasedContrast) {
        case (.light, false): SystemThemes.light
        case (.dark, false): SystemThemes.dark
        case (.light, true): SystemThemes.lightHighContrast
        case (.dark, true): SystemThemes.darkHighContrast
        }
    }

    @MainActor
    private enum SystemThemes {
        static let light = resolve(.light, increasedContrast: false)
        static let dark = resolve(.dark, increasedContrast: false)
        static let lightHighContrast = resolve(.light, increasedContrast: true)
        static let darkHighContrast = resolve(.dark, increasedContrast: true)

        #if os(macOS)
        static func resolve(_ scheme: Scheme, increasedContrast: Bool) -> TerminalTheme {
            let name: NSAppearance.Name = switch (scheme, increasedContrast) {
            case (.light, false): .aqua
            case (.dark, false): .darkAqua
            case (.light, true): .accessibilityHighContrastAqua
            case (.dark, true): .accessibilityHighContrastDarkAqua
            }
            let appearance = NSAppearance(named: name) ?? NSAppearance.currentDrawing()
            let black = TerminalColor(red: UInt16(0), green: 0, blue: 0)
            var colors = (foreground: black, background: black)
            appearance.performAsCurrentDrawingAppearance {
                colors = (color(NSColor.textColor), color(NSColor.textBackgroundColor))
            }
            return TerminalTheme(scheme: scheme, foreground: colors.foreground, background: colors.background)
        }

        static func color(_ color: NSColor) -> TerminalColor {
            let srgb = color.usingColorSpace(.sRGB) ?? color
            return TerminalColor(unitRed: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
        }
        #else
        static func resolve(_ scheme: Scheme, increasedContrast: Bool) -> TerminalTheme {
            let traits = UITraitCollection { traits in
                traits.userInterfaceStyle = scheme == .dark ? .dark : .light
                traits.accessibilityContrast = increasedContrast ? .high : .normal
            }
            return TerminalTheme(
                scheme: scheme, foreground: color(UIColor.label.resolvedColor(with: traits)),
                background: color(UIColor.systemBackground.resolvedColor(with: traits))
            )
        }

        static func color(_ color: UIColor) -> TerminalColor {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return TerminalColor(unitRed: Double(red), green: Double(green), blue: Double(blue))
        }
        #endif
    }
}
