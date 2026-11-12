import Foundation

/// What a device calls itself (`Hello.deviceName`) is peer-controlled and shown in the host's pairing prompt, so it is
/// cleaned before use: control (Cc), format (Cf: bidi marks/isolates, zero-width, BOM, tag characters) and line or
/// paragraph separator (Zl/Zp) characters are removed, as is any combining mark past `maxCombiningMarks` in one
/// character; then it is trimmed and cut to `maxLength` characters and `maxBytes` UTF-8 bytes (at a character).
/// THE cleaner for every name or title that comes from elsewhere (#533).
public enum DeviceName {
    public static let maxLength = 100
    public static let maxBytes = 400
    /// Combining marks kept per character (Vietnamese, pointed Hebrew, keycaps need <= 3).
    public static let maxCombiningMarks = 4
    public static let fallback = "Device"

    public static func sanitized(_ raw: String) -> String {
        let cut = cleaned(raw)
        return cut.isEmpty ? fallback : cut
    }

    /// The stripping, trimming and cutting of `sanitized`, without the fallback: empty when nothing is left.
    public static func cleaned(_ raw: String) -> String {
        let trimmed = stripped(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var bytes = 0
        for character in trimmed.prefix(maxLength) {
            let size = character.utf8.count
            guard bytes + size <= maxBytes else { break }
            result.append(character)
            bytes += size
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when `stripped` would leave `name` as it is: nothing to strip, no character over the mark cap.
    public static func isClean(_ name: String) -> Bool {
        stripped(name).unicodeScalars.elementsEqual(name.unicodeScalars)
    }

    /// `raw` without unsafe scalars and with combining marks capped per character (not trimmed or cut). A zero-width
    /// joiner survives only inside an emoji ZWJ sequence: grapheme rules join it to what follows only there (GB11),
    /// so anywhere else it is the last scalar of its character.
    static func stripped(_ raw: String) -> String {
        var result = ""
        for character in raw {
            let all = Array(character.unicodeScalars)
            var marks = 0
            var lastKept: Unicode.Scalar?
            for (index, scalar) in all.enumerated() {
                if scalar == zeroWidthJoiner {
                    guard index < all.count - 1, all[index + 1] != zeroWidthJoiner, lastKept.map({ $0 != zeroWidthJoiner }) ?? false
                    else { continue }
                } else if isUnsafe(scalar) {
                    continue
                } else if isCombiningMark(scalar) {
                    marks += 1
                    if marks > maxCombiningMarks { continue }
                }
                result.unicodeScalars.append(scalar)
                lastKept = scalar
            }
        }
        return result
    }

    private static let zeroWidthJoiner: Unicode.Scalar = "\u{200D}"

    /// Scalars `stripped` removes (U+200D outside an emoji sequence too): anything invisible or that could make the
    /// text read differently from what it says.
    static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }
}
