import Foundation
import Markdown
import SwiftUI

/// Inline-only Agent Markdown for short strings drawn outside the transcript's prose blocks (question cards, #745).
/// Pure: the attributed string is what transcript prose builds (`InlineCodeKey` chips, presentation intents, links), so
/// a custom-drawn row can lay it out too.
enum InlineMarkdown {
    /// `string` with each line's inline markup (code spans as chips, emphasis, strong, strikethrough, links) as
    /// `AgentMarkdown.appendInline` writes it. Lines parse apart so the author's line breaks stay. A line that isn't one
    /// paragraph (heading, list item, quote, code, rule, blank) stays verbatim; a paragraph keeps the leading and
    /// trailing spaces cmark trims.
    static func parse(_ string: String) -> AttributedString {
        var out = AttributedString()
        for (index, line) in string.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { out += AttributedString("\n") }
            out += self.line(line)
        }
        return out
    }

    private static func line(_ line: Substring) -> AttributedString {
        let document = Document(parsing: String(line))
        guard document.childCount == 1, let paragraph = document.child(at: 0) as? Paragraph else { return AttributedString(line) }
        func space(_ character: Character) -> Bool { character == " " || character == "\t" }
        var text = AttributedString(line.prefix(while: space))
        for child in paragraph.children { AgentMarkdown.appendInline(child, codeSpans: .chip, to: &text) }
        text += AttributedString(String(line.reversed().prefix(while: space).reversed()))
        return text
    }

    /// What `prose` reads as, for accessibility: its characters without the code chips' no-break-space padding.
    static func plain(_ prose: AttributedString) -> String {
        prose.runs[InlineCodeKey.self].map { code, range in
            var text = Substring(String(prose[range].characters))
            if code == true {
                if text.hasPrefix(AgentMarkdown.chipPad) { text.removeFirst() }
                if text.hasSuffix(AgentMarkdown.chipPad) { text.removeLast() }
            }
            return String(text)
        }.joined()
    }

    static func plainText(_ string: String) -> String { plain(parse(string)) }

    /// `prose` as SwiftUI `Text` draws it without a `TextRenderer`: each code span tinted behind (the chip's colour, square
    /// corners) over its no-break-space padding.
    static func drawn(_ prose: AttributedString) -> AttributedString {
        var drawn = prose
        for (code, range) in prose.runs[InlineCodeKey.self] where code == true {
            drawn[range].swiftUI.backgroundColor = Color.primary.opacity(ChipRects.opacity)
        }
        return drawn
    }

    /// One `Text` for `prose`: code parts monospaced in the surrounding font (it fits secondary text too) and primary;
    /// links native `.link` runs. No `TextRenderer` (`ProseRenderer`): outside transcript cells it takes SwiftUI's
    /// RenderBox path, which crashes the app in the UI-test VM (its `archive.metallib` fails to load).
    @MainActor static func text(_ prose: AttributedString) -> SwiftUI.Text {
        AgentMarkdown.joined(AgentMarkdown.parts(of: drawn(prose)).map { part in
            part.code ? SwiftUI.Text(part.text).monospaced().foregroundStyle(.primary) : SwiftUI.Text(part.text)
        })
    }
}

/// A question card's text with inline Markdown (#745), labelled with its plain text. Takes the font and style around it.
struct InlineMarkdownText: View {
    let prose: AttributedString

    init(_ string: String) { prose = InlineMarkdown.parse(string) }

    var body: some View {
        InlineMarkdown.text(prose)
            .accessibilityLabel(Text(verbatim: InlineMarkdown.plain(prose)))
    }
}
