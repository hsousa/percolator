import Foundation

/// THE rule for an emoji icon (#1583), daemon and clients: exactly one emoji, drawn in colour. Skin tones, joined
/// sequences, flags and keycaps are one emoji; plain digits, text-style symbols and stacked marks are none.
public enum EmojiRule {
    /// The longest real sequences (a family with skin tones, a subdivision flag) are under 45 UTF-8 bytes.
    public static let maxBytes = 64

    private static let joiner: Unicode.Scalar = "\u{200D}"
    private static let emojiStyle: Unicode.Scalar = "\u{FE0F}"
    private static let keycap: Unicode.Scalar = "\u{20E3}"
    private static let blackFlag: Unicode.Scalar = "\u{1F3F4}"

    public static func isValid(_ text: String) -> Bool {
        guard text.utf8.count <= maxBytes, text.count == 1 else { return false }
        let scalars = Array(text.unicodeScalars)
        if scalars.count == 2, scalars.allSatisfy(isRegionalIndicator) { return true }
        if scalars.count == 3, scalars[0].isASCII, scalars[0].properties.isEmoji { return scalars[1] == emojiStyle && scalars[2] == keycap }
        let elements = scalars.split(separator: joiner, omittingEmptySubsequences: false)
        return elements.enumerated().allSatisfy { isElement($1, first: $0 == 0) }
    }

    /// What the person typed or picked as a valid emoji: trimmed, a symbol that is text by default (\u{2764}) in its emoji
    /// style. Nil when it isn't one emoji.
    public static func normalized(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValid(text) { return text }
        var scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, !first.isASCII, first.properties.isEmoji else { return nil }
        scalars.insert(emojiStyle, at: 1)
        let styled = String(String.UnicodeScalarView(scalars))
        return isValid(styled) ? styled : nil
    }

    /// One part of a joined sequence: a base, then nothing, the emoji style, a skin tone or (the black flag) tags.
    private static func isElement(_ scalars: ArraySlice<Unicode.Scalar>, first: Bool) -> Bool {
        guard let base = scalars.first, base.properties.isEmoji, !base.isASCII, !isRegionalIndicator(base) else { return false }
        let rest = Array(scalars.dropFirst())
        if rest.isEmpty { return !first || base.properties.isEmojiPresentation }
        if rest == [emojiStyle] { return true }
        if rest.count == 1 { return rest[0].properties.isEmojiModifier && base.properties.isEmojiModifierBase }
        return base == blackFlag && rest.last?.value == 0xE007F && rest.dropLast().allSatisfy { (0xE0030...0xE007A).contains($0.value) }
    }

    private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool { (0x1F1E6...0x1F1FF).contains(scalar.value) }
}
