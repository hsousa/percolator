import Foundation
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerMarkdownStyleTests {
    private typealias Style = ComposerMarkdownStyle.Style

    private struct Piece: Equatable, CustomStringConvertible {
        let text: String
        let style: Style
        init(_ text: String, _ style: Style) {
            self.text = text
            self.style = style
        }
        var description: String { "\(text.debugDescription):\(style.rawValue)" }
    }

    private func pieces(_ text: String) -> [Piece] {
        let string = text as NSString
        return ComposerMarkdownStyle.runs(in: text).map {
            Piece(string.substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)), $0.style)
        }
    }

    @Test func plainAndEmptyTextHaveNoRuns() {
        #expect(pieces("").isEmpty)
        #expect(pieces("just some words\nand a second line").isEmpty)
    }

    @Test func strongKeepsItsDelimitersDimmed() {
        #expect(pieces("a **b** c") == [Piece("**", [.strong, .syntax]), Piece("b", .strong), Piece("**", [.strong, .syntax])])
        #expect(pieces("__b__") == [Piece("__", [.strong, .syntax]), Piece("b", .strong), Piece("__", [.strong, .syntax])])
    }

    @Test func emphasisWithEitherDelimiter() {
        #expect(pieces("*a* _b_") == [
            Piece("*", [.emphasis, .syntax]), Piece("a", .emphasis), Piece("*", [.emphasis, .syntax]),
            Piece("_", [.emphasis, .syntax]), Piece("b", .emphasis), Piece("_", [.emphasis, .syntax]),
        ])
    }

    @Test func tripleDelimitersAreStrongAndEmphasis() {
        #expect(pieces("***a***") == [
            Piece("*", [.emphasis, .syntax]), Piece("**", [.strong, .emphasis, .syntax]), Piece("a", [.strong, .emphasis]),
            Piece("**", [.strong, .emphasis, .syntax]), Piece("*", [.emphasis, .syntax]),
        ])
    }

    @Test func emphasisNestsInsideStrong() {
        #expect(pieces("**a *b* c**") == [
            Piece("**", [.strong, .syntax]), Piece("a ", .strong), Piece("*", [.strong, .emphasis, .syntax]),
            Piece("b", [.strong, .emphasis]), Piece("*", [.strong, .emphasis, .syntax]), Piece(" c", .strong),
            Piece("**", [.strong, .syntax]),
        ])
    }

    @Test func aCloserSkipsOtherDelimitersAndDropsThoseItSpans() {
        #expect(pieces("*a _b* c_") == [
            Piece("*", [.emphasis, .syntax]), Piece("a _b", .emphasis), Piece("*", [.emphasis, .syntax]),
        ])
    }

    @Test func codeHidesTheMarkupInsideIt() {
        #expect(pieces("`a **b**`") == [Piece("`", [.code, .syntax]), Piece("a **b**", .code), Piece("`", [.code, .syntax])])
        #expect(pieces("``a`b``") == [Piece("``", [.code, .syntax]), Piece("a`b", .code), Piece("``", [.code, .syntax])])
    }

    @Test func unclosedDelimitersStayPlain() {
        #expect(pieces("**a").isEmpty)
        #expect(pieces("`a").isEmpty)
        #expect(pieces("a** b").isEmpty)
        #expect(pieces("~~a").isEmpty)
    }

    @Test func delimitersNeedFlankingAndUnderscoresWordBoundaries() {
        #expect(pieces("snake_case_name").isEmpty)
        #expect(pieces("2 * 3 * 4").isEmpty)
        #expect(pieces("** a **").isEmpty)
    }

    @Test func backslashEscapesADelimiter() {
        #expect(pieces("\\*a\\*").isEmpty)
        #expect(pieces("\\`a`").isEmpty)
    }

    @Test func strikethroughNeedsTwoTildes() {
        #expect(pieces("~~x~~") == [Piece("~~", [.strike, .syntax]), Piece("x", .strike), Piece("~~", [.strike, .syntax])])
        #expect(pieces("~x~").isEmpty)
    }

    @Test func headingsNeedASpaceAndAtMostSixHashes() {
        #expect(pieces("# Title") == [Piece("#", [.heading, .syntax]), Piece(" Title", .heading)])
        #expect(pieces("### T") == [Piece("###", [.heading, .syntax]), Piece(" T", .heading)])
        #expect(pieces("##") == [Piece("##", [.heading, .syntax])])
        #expect(pieces("#tag").isEmpty)
        #expect(pieces("####### x").isEmpty)
    }

    @Test func listMarkers() {
        #expect(pieces("- a") == [Piece("-", .listMarker)])
        #expect(pieces("* a") == [Piece("*", .listMarker)])
        #expect(pieces("+ a") == [Piece("+", .listMarker)])
        #expect(pieces("1. a") == [Piece("1.", .listMarker)])
        #expect(pieces("  10) a") == [Piece("10)", .listMarker)])
        #expect(pieces("-a").isEmpty)
        #expect(pieces("- *b*") == [
            Piece("-", .listMarker), Piece("*", [.emphasis, .syntax]), Piece("b", .emphasis), Piece("*", [.emphasis, .syntax]),
        ])
    }

    @Test func nestedListMarkersAtAnyIndent() {
        #expect(pieces("      - a") == [Piece("-", .listMarker)])
        #expect(pieces("    10. a") == [Piece("10.", .listMarker)])
    }

    @Test func quotesAndListItemsAreIndentedParagraphs() {
        typealias Paragraph = ComposerMarkdownStyle.Paragraph
        let text = "- a\n> q\nplain\n```\n- x\n```\n>   1. b\n  - c"
        #expect(ComposerMarkdownStyle.paragraphs(in: text) == [
            Paragraph(range: 0..<4, quoteDepth: 0, listItem: true, contentStart: 2),
            Paragraph(range: 4..<8, quoteDepth: 1, listItem: false, contentStart: 6),
            Paragraph(range: 26..<35, quoteDepth: 1, listItem: true, contentStart: 33),
            Paragraph(range: 35..<40, quoteDepth: 0, listItem: true, contentStart: 39),
        ])
        #expect(ComposerMarkdownStyle.paragraphs(in: "plain\n# h").isEmpty)
    }

    @Test func quotesStyleTheWholeLine() {
        #expect(pieces("> q") == [Piece(">", [.quote, .syntax]), Piece(" q", .quote)])
        #expect(pieces("> **b**") == [
            Piece(">", [.quote, .syntax]), Piece(" ", .quote), Piece("**", [.quote, .strong, .syntax]),
            Piece("b", [.quote, .strong]), Piece("**", [.quote, .strong, .syntax]),
        ])
    }

    @Test func fencedBlocksAreCodeUntilTheirClosingFence() {
        let text = "```swift\nlet *a* = 1\n```\nafter *x*"
        #expect(pieces(text) == [
            Piece("```", [.code, .syntax]), Piece("swift\nlet *a* = 1\n", .code), Piece("```", [.code, .syntax]),
            Piece("*", [.emphasis, .syntax]), Piece("x", .emphasis), Piece("*", [.emphasis, .syntax]),
        ])
    }

    @Test func aFenceClosesOnlyWithItsOwnCharacterAndLength() {
        #expect(pieces("````\na\n```\n*b*") == [Piece("````", [.code, .syntax]), Piece("\na\n```\n*b*", .code)])
        #expect(pieces("~~~\na\n```\n~~~") == [Piece("~~~", [.code, .syntax]), Piece("\na\n```\n", .code), Piece("~~~", [.code, .syntax])])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(pieces("```\n**a**") == [Piece("```", [.code, .syntax]), Piece("\n**a**", .code)])
    }

    @Test func chipsAreNeverStyled() {
        #expect(pieces("**\u{FFFC}**") == [Piece("**", [.strong, .syntax]), Piece("**", [.strong, .syntax])])
        #expect(pieces("**a\u{FFFC}b**") == [
            Piece("**", [.strong, .syntax]), Piece("a", .strong), Piece("b", .strong), Piece("**", [.strong, .syntax]),
        ])
    }

    @Test func offsetsAreUTF16PastEmoji() {
        let family = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(pieces("\(family) **b**") == [Piece("**", [.strong, .syntax]), Piece("b", .strong), Piece("**", [.strong, .syntax])])
        #expect(pieces("**\(family)**") == [Piece("**", [.strong, .syntax]), Piece(family, .strong), Piece("**", [.strong, .syntax])])
    }

    @Test func eachLineIsItsOwnInlineScope() {
        #expect(pieces("*a\nb*").isEmpty)
        #expect(pieces("*a*\r\n*b*") == [
            Piece("*", [.emphasis, .syntax]), Piece("a", .emphasis), Piece("*", [.emphasis, .syntax]),
            Piece("*", [.emphasis, .syntax]), Piece("b", .emphasis), Piece("*", [.emphasis, .syntax]),
        ])
    }

    // MARK: Code ranges (#1712)

    private func strings(_ ranges: [Range<Int>], in text: String) -> [String] {
        ranges.map { (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
    }

    @Test func inlineCodeSpansAreReportedWithTheirBackticks() {
        let text = "a `b` ``c ` d``\n> `q`\n`open\n```\n`x`\n```"
        let scan = ComposerMarkdownStyle.scan(text)
        #expect(strings(scan.codeSpans, in: text) == ["`b`", "``c ` d``", "`q`"], "never a fence's content, nor an unclosed span")
    }

    @Test func fencedBlocksReportTheirCodeAndLanguage() {
        let text = "a\n```swift title\nlet a\n\n```\nb\n~~~\nopen"
        let blocks = ComposerMarkdownStyle.scan(text).codeBlocks
        #expect(strings(blocks.map(\.range), in: text) == ["```swift title\nlet a\n\n```\n", "~~~\nopen"])
        #expect(strings(blocks.map(\.content), in: text) == ["let a\n\n", "open"])
        #expect(blocks.map(\.language) == ["swift", nil])
    }

    @Test func aFenceWithNothingAfterItIsAnEmptyBlock() {
        let blocks = ComposerMarkdownStyle.scan("```").codeBlocks
        #expect(blocks == [.init(range: 0..<3, content: 3..<3, language: nil)])
        #expect(ComposerMarkdownStyle.scan("```\n```").codeBlocks == [.init(range: 0..<7, content: 4..<4, language: nil)])
    }
}
