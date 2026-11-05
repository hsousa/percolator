import Foundation

/// The terminal font preference (#125). A client preference (the Mac app's `UserDefaults` / `@AppStorage`), never
/// daemon state. Stored values are untrusted: anything unusable falls back to the default, sizes clamp into `sizeRange`.
public struct TerminalFontSetting: Equatable, Sendable {
    public static let familyKey = "terminalFontFamily"
    public static let sizeKey = "terminalFontSize"
    public static let defaultSize: Double = 13
    public static let sizeRange: ClosedRange<Double> = 9...24

    /// Family or PostScript name; nil = system monospaced.
    public let family: String?
    public let size: Double

    /// Empty or whitespace-only family -> nil. Nil or NaN size -> default; otherwise clamped to `sizeRange`.
    public init(storedFamily: String?, storedSize: Double?) {
        let trimmed = storedFamily?.trimmingCharacters(in: .whitespacesAndNewlines)
        family = trimmed?.isEmpty == false ? trimmed : nil
        if let storedSize, !storedSize.isNaN {
            size = min(max(storedSize, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        } else {
            size = Self.defaultSize
        }
    }
}
