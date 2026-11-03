import Foundation

/// A project tint on the wire: exactly `#RRGGBB`. One definition for the daemon (which refuses anything else) and the
/// clients (which turn it into a colour).
public enum TintHex {
    /// The daemon's built-in tint (Percolator crimson) when no layer sets `appearance.tint`; the daemon reports it as
    /// `inherited`, and clients show it as Default.
    public static let builtInDefault = "#B3122E"

    /// `text` uppercased when it is `#` and six ASCII hex digits, else nil.
    public static func normalized(_ text: String) -> String? {
        guard text.count == 7, text.first == "#", text.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return text.uppercased()
    }

    /// Red, green and blue as fractions of full intensity (0 ... 1), nil when `text` isn't a valid tint.
    public static func components(_ text: String) -> (red: Double, green: Double, blue: Double)? {
        guard let hex = normalized(text), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}
