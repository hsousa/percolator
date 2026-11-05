import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A sent prompt's attachment tokens (`[Image #n]`, `[File #n]`) as styled inline runs in one `AttributedString`, so the
/// bubble keeps a single selectable `Text` (clamp and row height unchanged: the run text `Image #n` is shorter than the
/// token, same line height). AppKit-free. The raw text stays what Copy, the accessibility label and retry use.
enum PromptTokenRuns {
    /// Medium weight at body size, accent text on a faint neutral wash (`Color` has no tertiary fill; this reads as one on
    /// the bubble's `.fill.secondary`).
    static let chipFont = Font.body.weight(.medium)
    static let chipForeground = Color.accentColor
    static let chipBackground = Color.primary.opacity(0.1)

    /// Tokens = `ComposerAttachments.tokenRegex` matches (the send side's rule). `text` with every token whose number has an attachment carrying `info` (`PromptAttachmentRow.items`: no-`info` entries dropped, first per number wins)
    /// replaced by a chip run `Image #n` / `File #n`; other text, including unmatched tokens, unchanged. Nil when no token
    /// matched, so the caller keeps its plain `Text(verbatim:)`.
    static func attributed(text: String, attachments: [PromptAttachment]?) -> AttributedString? {
        guard let attachments, !attachments.isEmpty else { return nil }
        // Same rule as the tiles under the bubble: entries without `info` dropped, then the first per number wins.
        let attached = Set(PromptAttachmentRow.items(attachments).map(\.number))
        var result = AttributedString()
        var cursor = text.startIndex
        var matched = false
        var lastChipEnd: String.Index?
        for match in text.matches(of: ComposerAttachments.tokenRegex) {
            guard let number = Int(match.output.2), attached.contains(number) else { continue }
            result += AttributedString(text[cursor..<match.range.lowerBound])
            // Brackets are dropped, so touching chips would read as one: an unstyled hair space keeps them apart.
            if lastChipEnd == match.range.lowerBound { result += AttributedString("\u{200A}") }
            var chip = AttributedString("\(match.output.1) #\(number)")
            chip.font = chipFont
            chip.foregroundColor = chipForeground
            chip.backgroundColor = chipBackground
            result += chip
            cursor = match.range.upperBound
            lastChipEnd = cursor
            matched = true
        }
        guard matched else { return nil }
        result += AttributedString(text[cursor...])
        return result
    }
}
