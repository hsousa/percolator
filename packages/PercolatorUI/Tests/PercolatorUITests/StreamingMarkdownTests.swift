import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

/// Closing a streaming reply's unfinished tail before it is parsed (#553).
@Suite(.timeLimit(.minutes(1))) struct MarkdownTailTests {
    @Test(arguments: [
        ("**bold", "**bold**"),
        ("*it", "*it*"),
        ("_it", "_it_"),
        ("__strong", "__strong__"),
        ("~~gone", "~~gone~~"),
        ("`code", "`code`"),
        ("``a ` b", "``a ` b``"),
        ("[link", "[link]()"),
        ("[link]", "[link]()"),
        ("[link](https://ex", "[link](https://ex)"),
        ("see ![alt", "see ![alt]()"),
    ])
    func eachOpenConstructIsClosed(tail: String, closed: String) {
        #expect(MarkdownTail.close(tail) == closed)
    }

    @Test(arguments: [
        ("**bold *both", "**bold *both***"),
        ("[**a", "[**a**]()"),
        ("**a [b", "**a [b]()**"),
        ("_a **b ~~c", "_a **b ~~c~~**_"),
        ("`a **b", "`a **b`"),
        ("**a `b", "**a `b`**"),
    ])
    func nestedConstructsCloseInsideOut(tail: String, closed: String) {
        #expect(MarkdownTail.close(tail) == closed)
    }

    @Test(arguments: [
        ("text **", "text"),
        ("a `", "a"),
        ("`", ""),
        ("x [", "x"),
        ("**a _", "**a**"),
    ])
    func anOpenerWithNothingAfterItIsHeldBack(tail: String, closed: String) {
        #expect(MarkdownTail.close(tail) == closed)
    }

    @Test func aCloserNeverFollowsTrailingSpace() {
        #expect(MarkdownTail.close("**bold ") == "**bold**")
        #expect(MarkdownTail.close("**bold\n") == "**bold**")
    }

    @Test(arguments: [
        "**a** and `b` and [c](d) and ~~e~~",
        "snake_case and 2 * 3",
        #"\*not emphasis"#,
        "- [ ]",
        "- [x]",
        "",
        "plain\n",
    ])
    func finishedOrLiteralTextIsUnchanged(tail: String) {
        #expect(MarkdownTail.close(tail) == tail)
    }

    @Test func emphasisSpansTheLinesOfOneParagraph() {
        #expect(MarkdownTail.close("**a\nb") == "**a\nb**")
    }

    @Test func anEarlierBlocksUnclosedSpanStaysLiteral() {
        #expect(MarkdownTail.close("- **a\n- b") == "- **a\n- b")
        #expect(MarkdownTail.close("# *T\nbody **x") == "# *T\nbody **x**")
    }

    /// The parser ends an unclosed fence at the end of the text by itself; nothing inside it is closed as inline.
    @Test(arguments: [
        "```swift\nlet a",
        "```swift\nlet a\n",
        "~~~~\nx",
        "````\n```\ninner **b",
        "```",
        "  ```\nx `y",
        "```\n**a `b",
        "1. step\n\n    ```\n    let a = **b",
    ])
    func anOpenFenceIsLeftAsIs(tail: String) {
        #expect(MarkdownTail.close(tail) == tail)
    }

    @Test func spansAfterAClosedFenceAreClosed() {
        #expect(MarkdownTail.close("```\na\n```\nafter **b") == "```\na\n```\nafter **b**")
    }

    @Test(arguments: [
        ("Intro\n-", "Intro"),
        ("Intro\n- ", "Intro"),
        ("- a\n  - ", "- a"),
        ("1. a\n2.", "1. a"),
        ("1. a\n2) ", "1. a"),
        ("Text\n#", "Text"),
        ("Text\n## ", "Text"),
        ("Title\n==", "Title"),
        ("Para\n---", "Para"),
        ("*", ""),
    ])
    func aLoneMarkerLineIsHeldBack(tail: String, closed: String) {
        #expect(MarkdownTail.close(tail) == closed)
    }

    @Test func halfWrittenSpansRenderAsTheyAreHeading() throws {
        let blocks = AgentMarkdown.parse(MarkdownTail.close("Say **hi and `x"), imageScheme: nil)
        guard case .prose(let rows)? = blocks.first, blocks.count == 1, let prose = rows.first?.text else { throw Failure("\(blocks)") }
        #expect(String(prose.characters) == "Say hi and \u{2009}x\u{2009}")
        let hi = try #require(prose.range(of: "hi"))
        #expect(prose[hi].inlinePresentationIntent == .stronglyEmphasized)
    }

    private struct Failure: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }
}

/// Incremental parsing of a streaming reply (#553): finished blocks are parsed once, each update parses only the tail.
@Suite(.timeLimit(.minutes(1))) struct StreamingMarkdownTests {
    /// Every prefix of `text`, one character longer each time (a reply streaming in).
    private func stream(_ text: String, into model: StreamingMarkdown) -> [AgentMarkdownBlock] {
        var blocks: [AgentMarkdownBlock] = []
        var index = text.startIndex
        while index < text.endIndex {
            index = text.index(after: index)
            blocks = model.blocks(for: String(text[..<index]))
        }
        return blocks
    }

    static let corpus = [
        "# Title\n\nFirst paragraph with **bold** and `code`.\n\nSecond paragraph, a [link](https://example.com).\n\n"
            + "- one\n- two\n  - nested\n\n1. a\n2. b\n\n> quoted *text*\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\n"
            + "| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter table.\n\n---\n\nEnd.",
        "Intro\n\n- a\n\n- b\n\n  more b\n\nOutro",
        "Para one\nsoft line\n\nPara two  \nhard break\n\n    indented code\n\n    more\n\nDone",
        "Text with snake_case and 2 * 3 math.\n\n~~gone~~ and ***both***\n\n> a\n\n> b\n\n- [ ] todo\n- [x] done",
        "1. first\n\n2. second\n\nAfter.\n\n~~~\ntilde\n\n~~~\n\nLast **words**.",
        "See [docs].\n\nMore text.\n\n[docs]: https://x.test",
        "[d]: https://x.test\n\nIntro.\n\nUse [d] here.",
        "<!--\nnote\n\nhidden text\n-->\n\nAfter",
        "<pre>\nkept\n\nas is\n</pre>\n\nAfter **all**",
        "- item\n\n      ```\n      code\n\n      more\n      ```\n\nEnd",
        "> quoted\n> more\n\n> again\n\nAfter **x**\n\n- a\n  - b\n\n  later\n\n  > in item\n\nEnd",
        "1. one\n2. two\n\n   under two\n\nPara\n\n> - quoted item\n\nLast",
        "See ![shot](https://example.com/a.png) here\n\n![](https://img.test/b.png)\n\n"
            + "[![build](https://img.shields.io/b.svg)](https://ci.test)\n\n<details>\n<summary>More</summary>\n\nBody\n</details>\n\nEnd",
    ]

    @Test(arguments: corpus)
    func theFinishedStreamIsTheFinishedRender(text: String) {
        let model = StreamingMarkdown()
        #expect(stream(text, into: model) == AgentMarkdown.parse(text, imageScheme: nil))
    }

    @Test(arguments: corpus)
    func aWholeTextAtOnceIsTheFinishedRender(text: String) {
        #expect(StreamingMarkdown().blocks(for: text) == AgentMarkdown.parse(text, imageScheme: nil))
    }

    @Test func finishedBlocksAreParsedOnce() {
        let model = StreamingMarkdown()
        _ = stream("First para.\n\nSecond para, still streaming", into: model)
        #expect(model.chunkParses == 1)
        _ = model.blocks(for: "First para.\n\nSecond para, still streaming more")
        #expect(model.chunkParses == 1)
    }

    @Test func eachUpdateParsesOnlyTheTail() {
        let model = StreamingMarkdown()
        let head = String(repeating: "A finished paragraph.\n\n", count: 50)
        _ = model.blocks(for: head + "Tail")
        _ = model.blocks(for: head + "Tail grows")
        #expect(model.lastTailLength == "Tail grows".utf8.count)
        #expect(model.chunkParses == 1)
    }

    @Test func sameTextDoesNotParseAgain() {
        let model = StreamingMarkdown()
        _ = model.blocks(for: "Hello **there")
        let parses = model.tailParses
        _ = model.blocks(for: "Hello **there")
        #expect(model.tailParses == parses)
    }

    @Test func noBoundaryBetweenItemsOfOneList() {
        let model = StreamingMarkdown()
        let text = "- a\n\n- b\n\n- c"
        #expect(stream(text, into: model) == AgentMarkdown.parse(text, imageScheme: nil))
        #expect(model.chunkParses == 0)
    }

    @Test func noBoundaryInsideAFence() {
        let model = StreamingMarkdown()
        _ = stream("```\na\n\nb\n```\n\nNext", into: model)
        #expect(model.chunkParses == 1)
        #expect(model.lastTailLength == "Next".utf8.count)
    }

    @Test func textThatIsNotAnAppendStartsOver() {
        let model = StreamingMarkdown()
        _ = stream("First para.\n\nSecond **bold", into: model)
        #expect(model.blocks(for: "Other text") == AgentMarkdown.parse("Other text", imageScheme: nil))
        #expect(model.blocks(for: "") == [])
    }

    @Test(arguments: [
        ("<!-- note", "-->"), ("<?php", "?>"), ("<![CDATA[x", "]]>"), ("<!DOCTYPE html", ">"),
        ("<pre>", "</pre>"), ("<SCRIPT src=a>", "</script>"), ("<style", "</style>"), ("   <textarea>", "</textarea>"),
    ])
    func htmlBlocksThatSpanBlankLinesKnowTheirEnd(line: String, end: String) {
        #expect(StreamingMarkdown.htmlBlockEnd(opening: line[...]) == end)
    }

    @Test(arguments: ["<!-- one line -->", "<pre>x</pre>", "<div>", "<prelude>", "    <pre>", "text"])
    func otherLinesOpenNoSpanningHTMLBlock(line: String) {
        #expect(StreamingMarkdown.htmlBlockEnd(opening: line[...]) == nil)
    }

    @Test func anEditBehindTheKeptBlocksStartsOver() {
        let model = StreamingMarkdown()
        _ = model.blocks(for: "First para.\n\nSecond\nthird")
        let edited = "First para.\n\nSecxnd\nthird more"
        #expect(model.blocks(for: edited) == AgentMarkdown.parse(edited, imageScheme: nil))
    }

    @Test func aReferenceDefinitionTurnsChunkingOff() {
        let model = StreamingMarkdown()
        _ = stream("Intro.\n\n[d]: https://x.test\n\nUse [d].\n\nMore", into: model)
        #expect(model.lastTailLength == "Intro.\n\n[d]: https://x.test\n\nUse [d].\n\nMore".utf8.count)
    }

    @Test func adjacentProseChunksJoinIntoOneRun() {
        let model = StreamingMarkdown()
        let blocks = stream("One.\n\nTwo.\n\nThree **x", into: model)
        #expect(blocks.count == 1)
        #expect(model.chunkParses == 2)
        #expect(blocks == AgentMarkdown.parse("One.\n\nTwo.\n\nThree **x**", imageScheme: nil))
    }

    @Test func aHalfWrittenFenceShowsAsACodeBlock() {
        let blocks = StreamingMarkdown().blocks(for: "Look:\n\n```swift\nlet a = 1")
        #expect(blocks.last == .code("let a = 1", language: "swift"))
    }

    /// What a reply that just finished keeps showing until its finished parse lands (#629): its last streamed blocks,
    /// only when the stream ended on exactly the finished text.
    @Test func theLastStreamedBlocksAreKeptOnlyForTheTextTheyCameFrom() {
        let streaming = StreamingMarkdown()
        #expect(streaming.lastBlocks(for: "") == nil)
        let text = "Intro.\n\n```swift\nlet a = 1\n```"
        let blocks = streaming.blocks(for: text)
        let parses = streaming.tailParses
        #expect(streaming.lastBlocks(for: text) == blocks)
        #expect(streaming.tailParses == parses)
        #expect(streaming.lastBlocks(for: text + " more") == nil)
        #expect(streaming.lastBlocks(for: "Intro.\n\n```swift\nlet b = 1\n```") == nil)
    }
}
