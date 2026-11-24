import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

/// Question and option text (#745): inline markup only, every line's layout kept.
@Suite(.timeLimit(.minutes(1))) struct InlineMarkdownTests {
    private let thin = AgentMarkdown.chipPad

    private func codeRuns(_ prose: AttributedString) -> [String] {
        prose.runs[InlineCodeKey.self].compactMap { code, range in code == true ? String(prose[range].characters) : nil }
    }

    @Test func aCodeSpanIsAChipWithoutBackticks() {
        let prose = InlineMarkdown.parse("Rename `something` now?")
        #expect(String(prose.characters) == "Rename \(thin)something\(thin) now?")
        #expect(codeRuns(prose) == ["\(thin)something\(thin)"])
    }

    @Test func emphasisStrongAndLinksBecomeAttributes() {
        let prose = InlineMarkdown.parse("*a* **b** [c](https://example.com)")
        #expect(String(prose.characters) == "a b c")
        let intents = prose.runs[\.inlinePresentationIntent].compactMap { intent, range in
            intent.map { (String(prose[range].characters), $0) }
        }
        #expect(intents.map(\.0) == ["a", "b"])
        #expect(intents.map(\.1) == [.emphasized, .stronglyEmphasized])
        let links = prose.runs[\.link].compactMap { link, range in link.map { (String(prose[range].characters), $0) } }
        #expect(links.map(\.0) == ["c"])
        #expect(links.map(\.1) == [URL(string: "https://example.com")])
    }

    @Test func bareHTTPURLsLinkWithoutTrailingPunctuation() {
        let prose = InlineMarkdown.parse("Gist: https://gist.github.com/hsousa/8017d5094a. Also www.example.com and a@b.com `https://code.test`")
        let links = prose.runs[\.link].compactMap { link, range in link.map { (String(prose[range].characters), $0) } }
        #expect(links.map(\.0) == ["https://gist.github.com/hsousa/8017d5094a"])
    }

    @Test func lineBreaksAreKept() {
        let prose = InlineMarkdown.parse("First `a`\nSecond *b*\n\nFourth")
        #expect(String(prose.characters) == "First \(thin)a\(thin)\nSecond b\n\nFourth")
        #expect(codeRuns(prose) == ["\(thin)a\(thin)"])
    }

    @Test func blockLinesStayVerbatim() {
        for line in ["# of retries?", "- one `x`", "1. first", "> quoted", "    indented code", "```", "---"] {
            let prose = InlineMarkdown.parse(line)
            #expect(String(prose.characters) == line, "\(line)")
            #expect(codeRuns(prose).isEmpty, "\(line)")
            #expect(prose.runs.count == 1, "\(line)")
        }
        let mixed = InlineMarkdown.parse("Pick one:\n- `a`\n- `b`")
        #expect(String(mixed.characters) == "Pick one:\n- `a`\n- `b`")
    }

    @Test func unparsedMarkersStayLiteral() {
        #expect(String(InlineMarkdown.parse("an `unclosed span").characters) == "an `unclosed span")
        #expect(String(InlineMarkdown.parse("a * b").characters) == "a * b")
    }

    @Test func emptyAndBlankLinesStay() {
        #expect(InlineMarkdown.parse("").characters.isEmpty)
        #expect(String(InlineMarkdown.parse("\n").characters) == "\n")
        #expect(String(InlineMarkdown.parse("a\n   \nb").characters) == "a\n   \nb")
    }

    @Test func theLineKeepsItsLeadingSpaces() {
        // cmark drops a paragraph's leading spaces; the verbatim text kept them.
        #expect(String(InlineMarkdown.parse("  `x` y").characters) == "  \(thin)x\(thin) y")
    }

    @Test func htmlStaysText() {
        #expect(String(InlineMarkdown.parse("a <b>c</b>").characters) == "a <b>c</b>")
    }

    @Test func drawnTintsOnlyCodeSpansWithTheChipColour() {
        typealias Tint = AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute
        let drawn = InlineMarkdown.drawn(InlineMarkdown.parse("a `b` *c* [d](https://example.com)"))
        let tinted: [(String, Color)] = drawn.runs[Tint.self].compactMap { colour, range in
            colour.map { (String(drawn[range].characters), $0) }
        }
        #expect(tinted.map(\.0) == ["\(thin)b\(thin)"])
        #expect(tinted.map(\.1) == [Color.primary.opacity(ChipRects.opacity)])
        // Everything else the parse wrote stays.
        #expect(String(drawn.characters) == "a \(thin)b\(thin) c d")
        #expect(drawn.runs[\.link].contains { $0.0 == URL(string: "https://example.com") })
        #expect(InlineMarkdown.drawn(InlineMarkdown.parse("plain")).runs[Tint.self].allSatisfy { $0.0 == nil })
    }

    @Test func plainDropsTheChipPadding() {
        #expect(InlineMarkdown.plain(InlineMarkdown.parse("Rename `something` **now**?")) == "Rename something now?")
        // A narrow no-break space the author wrote outside a code span stays.
        #expect(InlineMarkdown.plain(InlineMarkdown.parse("a\(thin)b")) == "a\(thin)b")
        #expect(InlineMarkdown.plain(InlineMarkdown.parse("")) == "")
        #expect(InlineMarkdown.plainText("Use `x`, *y*") == "Use x, y")
    }
}
