import Foundation

/// What a device calls itself (`Hello.deviceName`) is peer-controlled and shown in the host's pairing prompt, so it is
/// cleaned before use: control characters (C0, C1) and bidi marks, embeddings, overrides and isolates (which could
/// make the prompt read differently from what it says) are removed, then it is trimmed and cut to 100 characters.
public enum DeviceName {
    public static let maxLength = 100
    public static let fallback = "Device"

    public static func sanitized(_ raw: String) -> String {
        let cut = cleaned(raw)
        return cut.isEmpty ? fallback : cut
    }

    /// The stripping, trimming and cutting of `sanitized`, without the fallback: empty when nothing is left.
    public static func cleaned(_ raw: String) -> String {
        let trimmed = stripped(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `raw` without control characters and bidi marks (not trimmed or cut).
    static func stripped(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: raw.unicodeScalars.filter { !isStripped($0) })
        return String(scalars)
    }

    private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.generalCategory == .control { return true }
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }
}
