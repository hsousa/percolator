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
    /// `chipBackground`'s opacity, for the drawn bubble (ADR 0014).
    static let chipBackgroundOpacity = 0.1

    /// A piece of a prompt's text: plain text, or a token's chip label (`Image #n`).
    enum Segment: Equatable, Sendable {
        case text(String)
        case token(String)
    }

    /// Tokens = `ComposerAttachments.tokenRegex` matches (the send side's rule). `text` split into plain segments and a
    /// chip label `Image #n` / `File #n` per token whose number has an attachment carrying `info`
    /// (`PromptAttachmentRow.items`: no-`info` entries dropped, first per number wins); other text, unmatched tokens
    /// included, stays plain. Nil when no token matched. Shared by the SwiftUI bubble and the drawn one (ADR 0014).
    static func segments(text: String, attachments: [PromptAttachment]?) -> [Segment]? {
        guard let attachments, !attachments.isEmpty else { return nil }
        // Same rule as the tiles under the bubble: entries without `info` dropped, then the first per number wins.
        let attached = Set(PromptAttachmentRow.items(attachments).map(\.number))
        var segments: [Segment] = []
        var cursor = text.startIndex
        var lastChipEnd: String.Index?
        for match in text.matches(of: ComposerAttachments.tokenRegex) {
            guard let number = Int(match.output.2), attached.contains(number) else { continue }
            let plain = String(text[cursor..<match.range.lowerBound])
            if !plain.isEmpty { segments.append(.text(plain)) }
            // Brackets are dropped, so touching chips would read as one: an unstyled hair space keeps them apart.
            if lastChipEnd == match.range.lowerBound { segments.append(.text("\u{200A}")) }
            segments.append(.token("\(match.output.1) #\(number)"))
            cursor = match.range.upperBound
            lastChipEnd = cursor
        }
        guard !segments.isEmpty else { return nil }
        if cursor < text.endIndex { segments.append(.text(String(text[cursor...]))) }
        return segments
    }

    /// The prompt as one `AttributedString`: its Markdown as the bubble draws it (`PromptMarkdown`; code, lists and quotes as
    /// styled lines, no boxes or bars), chips and known commands styled; nil when nothing is, so the caller keeps its plain
    /// `Text(verbatim:)`.
    static func attributed(text: String, attachments: [PromptAttachment]?, commands: KnownCommands = KnownCommands()) -> AttributedString? {
        let blocks = PromptMarkdown.blocks(text: text, attachments: attachments)
        guard blocks != [.init(spans: [.init(text: text)])] else { return nil }
        var result = AttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            if case .item(let marker, let indent) = block.kind {
                var label = AttributedString(String(repeating: " ", count: indent) + marker + " ")
                label.foregroundColor = .secondary
                result += label
            }
            for span in block.spans { result += run(span, in: block, commands: commands) }
        }
        return result
    }

    private static func run(_ span: PromptMarkdown.Span, in block: PromptMarkdown.Block, commands: KnownCommands) -> AttributedString {
        var run = AttributedString(span.text)
        var font: Font?
        if block.quoteDepth > 0 { run.foregroundColor = .secondary }
        if case .code = block.kind { font = TranscriptType.code }
        switch span.kind {
        case .text: break
        case .code:
            font = .body.monospaced()
            run.foregroundColor = .primary
            run.backgroundColor = .primary.opacity(ChipRects.opacity)
        case .token:
            font = chipFont
            run.foregroundColor = chipForeground
            run.backgroundColor = chipBackground
        case .command(let mark):
            if commands.contains(mark) { run.foregroundColor = .accentColor }
        }
        if !span.style.isDisjoint(with: [.strong, .heading]) { font = (font ?? .body).bold() }
        if span.style.contains(.emphasis) { font = (font ?? .body).italic() }
        if let font { run.font = font }
        if span.style.contains(.strike) { run.strikethroughStyle = .single }
        return run
    }
}
