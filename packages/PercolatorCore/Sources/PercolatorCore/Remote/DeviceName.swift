import Foundation

/// What a device calls itself (`Hello.deviceName`) is peer-controlled and shown in the host's pairing prompt, so it is
/// cleaned before use: control characters (C0, C1) and bidi marks, embeddings, overrides and isolates (which could
/// make the prompt read differently from what it says) are removed, then it is trimmed and cut to 100 characters.
enum DeviceName {
    static let maxLength = 100
    static let fallback = "Device"

    static func sanitized(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: raw.unicodeScalars.filter { !isStripped($0) })
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? fallback : cut
    }

    private static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.generalCategory == .control { return true }
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }
}
