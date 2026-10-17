import Foundation

/// How a repo-supplied command string is shown for approval. The repo controls these strings, so anything that could
/// make a command look different from what runs (newlines, control and bidi characters, zero-width characters, non-ASCII spaces) is
/// shown as a `\u{…}` escape, and long values are capped.
public enum TrustDisplay {
    public struct Preview: Equatable, Sendable {
        public let text: String
        public let isTruncated: Bool
    }

    /// `text` with invisible, control and direction-changing scalars made visible.
    public static func visible(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if isHidden(scalar) {
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// The visible form, cut to `limit` characters (plus an ellipsis) when longer.
    public static func preview(_ text: String, limit: Int) -> Preview {
        let shown = visible(text)
        guard shown.count > limit else { return Preview(text: shown, isTruncated: false) }
        return Preview(text: String(shown.prefix(limit)) + "…", isTruncated: true)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: true
        case .spaceSeparator: scalar != " "
        default: false
        }
    }
}
