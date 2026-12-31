import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// #1712: a sent prompt's text as the blocks and spans its bubble draws.
@Suite(.timeLimit(.minutes(1))) struct PromptMarkdownTests {
    private typealias Block = PromptMarkdown.Block
    private typealias Span = PromptMarkdown.Span

    private func blocks(_ text: String, _ attachments: [PromptAttachment]? = nil) -> [Block] {
        PromptMarkdown.blocks(text: text, attachments: attachments)
    }

    @Test(arguments: [
        "hi", "a\n\n  b\n", "| a | b |\n|---|---|", "[x](https://a.b)", "<b>x</b>", "2 * 3 * 4", "snake_case_name", "#hash", "a \\* b", "x\r\ny",
        "#", "``` a`b", "-", "\u{FFFC}",
        "src/**/*.swift", "a/*/b/*.c", "*.ts,*.js", "foo*.ts bar*.js", "**/*.md and **/*.txt", "a**b*c",
    ]) func whatTheComposerDoesNotStyleStaysAsTyped(_ text: String) {
        #expect(blocks(text) == [Block(spans: [Span(text: text)])])
    }

    @Test func inlineStylesDropTheirDelimiters() {
        #expect(blocks("a **b** *c* ~~d~~ `e`") == [Block(spans: [
            Span(text: "a "), Span(text: "b", style: .strong), Span(text: " "), Span(text: "c", style: .emphasis), Span(text: " "),
            Span(text: "d", style: .strike), Span(text: " "), Span(text: "e", kind: .code),
        ])])
    }

    @Test func aSpanInDoubleBackticksLosesItsPaddingSpaces() {
        #expect(blocks("`` `a` ``")[0].spans == [Span(text: "`a`", kind: .code)])
        #expect(blocks("` `")[0].spans == [Span(text: " ", kind: .code)])
    }

    @Test func codeAroundTokensKeepsItsInnerSpaces() {
        let images = [PromptRowLayoutTests.attachment(1), PromptRowLayoutTests.attachment(2)]
        #expect(blocks("`[Image #1] and [Image #2]`", images)[0].text == "Image #1 and Image #2")
        #expect(blocks("` [Image #1] x `", images)[0].text == "Image #1 x")
    }

    @Test func aHeadingLosesItsMark() {
        #expect(blocks("## Plan **x**\nb") == [Block(spans: [
            Span(text: "Plan ", style: .heading), Span(text: "x", style: [.heading, .strong]), Span(text: "\nb"),
        ])])
    }

    @Test func listsAndQuotesAreBlocksOfTheirOwn() {
        let found = blocks("Do:\n- a\n  - b\n10. c\n\n> q\n> r\n>> s\n> - t\nend")
        #expect(found.map(\.kind) == [
            .text, .item(marker: "•", indent: 0), .item(marker: "•", indent: 2), .item(marker: "10.", indent: 0), .text, .text, .text,
            .item(marker: "•", indent: 0), .text,
        ])
        #expect(found.map(\.text) == ["Do:", "a", "b", "c", "", "q\nr", "s", "t", "end"], "each without the break after it")
        #expect(found.map(\.quoteDepth) == [0, 0, 0, 0, 0, 1, 2, 1, 0])
        #expect(blocks("- ").map(\.text) == [""], "an empty item")
    }

    @Test func aBlankLineBeforeABlockIsKept() {
        #expect(blocks("a\n\n- b").map(\.text) == ["a\n", "b"])
    }

    @Test func aFenceIsACodeBlockAsTyped() {
        let found = blocks("x\n```swift\nlet **a**\n\n```\ny")
        #expect(found.map(\.kind) == [.text, .code(language: "swift"), .text])
        #expect(found.map(\.text) == ["x", "let **a**\n", "y"])
        #expect(blocks("```\n```").map(\.text) == [""])
    }

    @Test func tokensKeepTheirPlaceInsideAnyBlock() {
        let image = PromptRowLayoutTests.attachment(1)
        #expect(blocks("- **see [Image #1]** `[Image #1]`", [image])[0].spans == [
            Span(text: "see ", style: .strong), Span(text: "Image #1", kind: .token), Span(text: " "), Span(text: "Image #1", kind: .token),
        ])
        #expect(blocks("```\n[Image #1]\n```", [image])[0].spans == [Span(text: "Image #1")])
        #expect(blocks("[Image #1][Image #1]", [image])[0].text == "Image #1\u{200A}Image #1")
        #expect(blocks("\u{FFFC}[Image #1]", [image])[0].text == "\u{FFFC}Image #1", "a typed U+FFFC is not a token")
    }

    @Test func commandsAreMarkedOutsideCode() {
        #expect(blocks("/a then **/b** `/c`")[0].spans == [
            Span(text: "/a", kind: .command(.init(name: "a", isFirstWord: true))), Span(text: " then "),
            Span(text: "/b", style: .strong, kind: .command(.init(name: "b", isFirstWord: false))), Span(text: " "),
            Span(text: "/c", kind: .code),
        ])
        #expect(blocks("[Image #1] /a", [PromptRowLayoutTests.attachment(1)])[0].spans.last?.kind
            == .command(.init(name: "a", isFirstWord: false)))
    }

    /// Past the limit a prompt stays as typed: thousands of blocks are slow to lay out.
    @Test func aHugePromptIsNotFormatted() {
        let text = "**b** " + String(repeating: "x", count: PromptMarkdown.maxLength)
        #expect(blocks(text) == [Block(spans: [Span(text: text)])])
    }
}
