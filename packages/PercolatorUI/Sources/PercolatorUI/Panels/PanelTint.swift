import PercolatorProtocol
import SwiftUI
import Synchronization

/// THE panel tint rule (ADR 0050): a panel's one `#RRGGBB` tint (badges, row and card icons, board column accents)
/// becomes, per appearance, a fill, a text colour that reads on that fill (>= 4.5:1) and an accent that stands out from
/// the background (>= 3:1). Pure sRGB maths, the same on every client; renderers draw only what this returns.
/// Spec: `docs/internals/panels.md` Tint.
public enum PanelTint {
    public enum Appearance: CaseIterable, Sendable { case light, dark }

    /// sRGB components, 0 ... 1.
    public struct RGB: Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }

        init(_ components: (red: Double, green: Double, blue: Double)) {
            self.init(red: components.red, green: components.green, blue: components.blue)
        }

        /// `self` moved `amount` (0 ... 1) of the way to `other`.
        func mixed(towards other: RGB, by amount: Double) -> RGB {
            func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * amount }
            return RGB(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
        }

        /// WCAG 2 relative luminance.
        var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        var tuple: UnitRGB { (red, green, blue) }

        static let black = RGB(red: 0, green: 0, blue: 0)
        static let white = RGB(red: 1, green: 1, blue: 1)
    }

    /// One appearance's colours for a tint.
    public struct Pair: Equatable, Sendable {
        /// Behind a badge or a card's tinted header: a wash of the tint over the background.
        public let fill: RGB
        /// Text and symbols drawn on `fill`.
        public let text: RGB
        /// A row or card icon, a board column's bar, drawn on the plain background.
        public let accent: RGB
    }

    /// The tint of a node without one (or with anything that isn't `#RRGGBB`): system grey.
    public static let neutralHex = "#8E8E93"
    /// Text on the fill (WCAG AA, normal text).
    public static let textContrast = 4.5
    /// An accent on the background (WCAG AA, non-text).
    public static let accentContrast = 3.0
    /// How much tint the fill holds: more in dark, where a thin wash disappears.
    static func fillAmount(_ appearance: Appearance) -> Double { appearance == .light ? 0.14 : 0.2 }
    /// Steps of the walk towards black (light) or white (dark): 4 % each.
    static let steps = 25

    /// The background the rule checks against: the hardest of the surfaces a panel draws on (a Mac window's
    /// `#ECECEC` in light, iOS's `#2C2C2E` grouped cell in dark), so every lighter or darker one reads too.
    public static func background(_ appearance: Appearance) -> RGB {
        switch appearance {
        case .light: RGB(red: 236.0 / 255, green: 236.0 / 255, blue: 236.0 / 255)
        case .dark: RGB(red: 44.0 / 255, green: 44.0 / 255, blue: 46.0 / 255)
        }
    }

    /// The WCAG 2 contrast ratio of two colours, 1 ... 21.
    public static func contrast(_ first: RGB, _ second: RGB) -> Double {
        let (lighter, darker) = (max(first.luminance, second.luminance), min(first.luminance, second.luminance))
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The colours `hex` gives in `appearance`; the neutral tint's for nil or anything that isn't `#RRGGBB`.
    public static func pair(hex: String?, appearance: Appearance) -> Pair {
        let components = hex.flatMap(TintHex.components) ?? TintHex.components(neutralHex) ?? (0.5, 0.5, 0.5)
        let tint = RGB(components)
        let background = background(appearance)
        let fill = tint.mixed(towards: background, by: 1 - fillAmount(appearance))
        let target = appearance == .light ? RGB.black : RGB.white
        return Pair(
            fill: fill,
            text: walk(tint, towards: target, until: { contrast($0, fill) >= textContrast }),
            accent: walk(tint, towards: target, until: { contrast($0, background) >= accentContrast })
        )
    }

    /// `tint` itself when it already meets `goal`, else the first step towards `target` that does (`target` always
    /// does: the fill and background sit far from it).
    private static func walk(_ tint: RGB, towards target: RGB, until goal: (RGB) -> Bool) -> RGB {
        for step in 0..<steps {
            let candidate = tint.mixed(towards: target, by: Double(step) / Double(steps))
            if goal(candidate) { return candidate }
        }
        return target
    }

    /// A badge's or detail value's semantic role instead of a tint. Raw values are the wire names. Each is the system
    /// colour of the matching status token (`Tokens.swift`), so roles look like Percolator's own statuses.
    public enum Role: String, CaseIterable, Sendable {
        case neutral, info, success, attention, error, merged

        /// The system colour's sRGB value (light appearance); the rule derives both appearances from it.
        public var hex: String {
            switch self {
            case .neutral: PanelTint.neutralHex   // systemGray
            case .info: "#007AFF"                 // systemBlue (accent)
            case .success: "#34C759"              // statusSuccess, systemGreen
            case .attention: "#FF9500"            // statusWaiting, systemOrange
            case .error: "#FF3B30"                // statusError, systemRed
            case .merged: "#AF52DE"               // statusMerged, systemPurple
            }
        }
    }

    public static func pair(role: Role, appearance: Appearance) -> Pair {
        pair(hex: role.hex, appearance: appearance)
    }

    /// What icons, badges and marks draw with (#1488).
    public enum Ink: Equatable, Sendable {
        /// Their role's or tint's colours.
        case tint
        /// The selection's foreground colour, as the system draws text on it.
        case selection
    }

    /// A badge's fill on an emphasized selection: this much of the selection's foreground.
    static let selectionFillOpacity = 0.2

    /// An emphasized selection (a focused list's) replaces every tint: a tint has no contrast rule against it.
    public static func ink(on prominence: BackgroundProminence) -> Ink {
        prominence == .increased ? .selection : .tint
    }

    /// The SwiftUI colours of `hex`, switching with the appearance.
    public struct Colors: Sendable {
        public let fill: Color
        public let text: Color
        public let accent: Color
    }

    public static func colors(hex: String?) -> Colors {
        let hex = hex ?? neutralHex
        if let known = known.withLock({ $0[hex] }) { return known }
        let colors = derived(hex: hex)
        known.withLock {
            // A program picks its tints: never more than these.
            if $0.count >= 256 { $0.removeAll() }
            $0[hex] = colors
        }
        return colors
    }

    /// The colours already derived (#1673): every badge and icon asks as it scrolls into view.
    private static let known = Mutex<[String: Colors]>([:])

    private static func derived(hex: String) -> Colors {
        let (light, dark) = (pair(hex: hex, appearance: .light), pair(hex: hex, appearance: .dark))
        return Colors(
            fill: .appearance(light: light.fill.tuple, dark: dark.fill.tuple),
            text: .appearance(light: light.text.tuple, dark: dark.text.tuple),
            accent: .appearance(light: light.accent.tuple, dark: dark.accent.tuple)
        )
    }
}
