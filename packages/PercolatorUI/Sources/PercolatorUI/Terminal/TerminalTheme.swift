import Foundation

/// A 16-bit-per-channel sRGB colour, as terminals report them (OSC 10/11 `rgb:rrrr/gggg/bbbb`).
public struct TerminalColor: Hashable, Sendable {
    public var red: UInt16
    public var green: UInt16
    public var blue: UInt16

    public init(red: UInt16, green: UInt16, blue: UInt16) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// From 0...1 components (clamped; NaN = 0).
    public init(unitRed red: Double, green: Double, blue: Double) {
        self.init(red: Self.channel(red), green: Self.channel(green), blue: Self.channel(blue))
    }

    /// The xterm form a program reads back from an OSC 10/11 query.
    public var xcolor: String {
        String(format: "rgb:%04x/%04x/%04x", red, green, blue)
    }

    private static func channel(_ value: Double) -> UInt16 {
        guard value.isFinite else { return 0 }
        return UInt16((min(max(value, 0), 1) * 65_535).rounded())
    }
}

/// The terminal's default colours and its light/dark preference (#336). Built from the system's text colours for the
/// window's appearance (`TerminalTheme.system`, per platform), so a terminal looks as the rest of the app; the 16 ANSI
/// colours stay the engine's. A renderer reports `scheme` to programs (OSC 10/11 answers, `CSI ? 2031` updates), so it
/// must follow the appearance the terminal is shown in.
public struct TerminalTheme: Hashable, Sendable {
    public enum Scheme: Hashable, Sendable {
        case light
        case dark
    }

    public var scheme: Scheme
    public var foreground: TerminalColor
    public var background: TerminalColor

    public init(scheme: Scheme, foreground: TerminalColor, background: TerminalColor) {
        self.scheme = scheme
        self.foreground = foreground
        self.background = background
    }
}
