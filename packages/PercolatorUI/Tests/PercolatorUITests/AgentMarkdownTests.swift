import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AgentMarkdownTests {
    private func blocks(_ text: String, imageScheme: String? = nil) -> [AgentMarkdownBlock] {
        AgentMarkdown.parse(text, imageScheme: imageScheme)
    }

    private func prose(_ text: String) throws -> AttributedString {
        let blocks = blocks(text)
        try #require(blocks.count == 1, "expected one prose block: \(blocks)")
        guard case .prose(let prose) = blocks[0] else { throw Failure("not prose: \(blocks[0])") }
        return prose
    }

    private struct Failure: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }

    private func plain(_ text: AttributedString) -> String { String(text.characters) }

    /// The runs of `text` whose characters are exactly `part`.
    private func run(_ part: String, in text: AttributedString) throws -> AttributedString {
        let range = try #require(text.range(of: part), "no \"\(part)\" in \"\(plain(text))\"")
        return AttributedString(text[range])
    }

    // MARK: Blocks

    @Test func emptyAndBlankTextHaveNoBlocks() {
        #expect(blocks("").isEmpty)
        #expect(blocks("  \n\n \n").isEmpty)
    }

    @Test func consecutiveProseBlocksAreOneRunWithAGapBetween() throws {
        let text = try prose("# Title\n\nFirst para.\n\nSecond para.")
        #expect(plain(text) == "Title\n\nFirst para.\n\nSecond para.")
        // The gap line is small, not a full body line.
        let gaps = text.runs.filter { plain(AttributedString(text[$0.range])) == "\n" && $0.font != nil }
        #expect(gaps.count == 2)
    }

    @Test(arguments: [(1, "# H"), (2, "## H"), (3, "### H"), (6, "###### H")])
    func headingsCarryTheirLevel(level: Int, source: String) throws {
        let text = try prose(source)
        #expect(plain(text) == "H")
        #expect(text.runs.first?[HeadingKey.self] == level)
    }

    @Test func paragraphsDoNotCarryAHeadingLevel() throws {
        let text = try prose("Plain")
        #expect(text.runs.allSatisfy { $0[HeadingKey.self] == nil })
    }

    @Test func unorderedListsAlternateBulletsByDepth() throws {
        let text = try prose("- one\n- two\n  - nested\n    - deeper")
        #expect(plain(text) == "•  one\n•  two\n    ◦  nested\n        •  deeper")
        #expect(try run("•  ", in: text).runs.first?.foregroundColor == .secondary)
    }

    @Test func orderedListsCountFromTheirStart() throws {
        #expect(plain(try prose("3. three\n4. four")) == "3. three\n4. four")
        #expect(plain(try prose("1. a\n1. b\n1. c")) == "1. a\n2. b\n3. c")
    }

    @Test func taskListsShowTheirCheckboxes() throws {
        #expect(plain(try prose("- [x] done\n- [ ] todo")) == "☑︎ done\n☐ todo")
    }

    @Test func aListAfterAParagraphStartsOnItsOwnLineWithAGap() throws {
        #expect(plain(try prose("Intro:\n\n- a\n- b")) == "Intro:\n\n•  a\n•  b")
    }

    @Test func aListItemsLaterParagraphsStayInTheRun() throws {
        #expect(plain(try prose("- first\n\n  more of first\n- second")) == "•  first\n\nmore of first\n•  second")
    }

    @Test func quotesGetABarAndSecondaryText() throws {
        let text = try prose("> quoted *words*")
        #expect(plain(text) == "▍ quoted words")
        #expect(try run("quoted ", in: text).runs.first?.foregroundColor == .secondary)
        #expect(try run("words", in: text).runs.first?.inlinePresentationIntent == .emphasized)
    }

    @Test func aQuotesHardBreakLinesKeepTheBar() throws {
        #expect(plain(try prose("> one  \n> two")) == "▍ one\n▍ two")
    }

    @Test func linksInQuotesKeepTheirColour() throws {
        let text = try prose("> see [the docs](https://example.com)")
        #expect(try run("the docs", in: text).runs.first?.foregroundColor == nil)
        #expect(try run("see ", in: text).runs.first?.foregroundColor == .secondary)
    }

    @Test func aQuotedListKeepsItsBar() throws {
        #expect(plain(try prose("> - a\n> - b")) == "▍ •  a\n▍ •  b")
    }

    @Test func htmlBlocksShowAsText() throws {
        #expect(plain(try prose("<div>raw</div>")) == "<div>raw</div>")
    }

    @Test func fencedCodeIsItsOwnBlockWithoutTheTrailingNewline() {
        #expect(blocks("Before\n\n```swift\nlet a = 1\n```\n\nAfter") == [
            .prose(AttributedString("Before")),
            .code("let a = 1", language: "swift"),
            .prose(AttributedString("After")),
        ])
        #expect(blocks("```\nplain\n```") == [.code("plain", language: nil)])
    }

    @Test func aCodeBlockAtTheEndLeavesNoEmptyProse() {
        #expect(blocks("```\nx\n") == [.code("x", language: nil)])
    }

    @Test func rulesSplitProse() {
        #expect(blocks("a\n\n---\n\nb") == [.prose(AttributedString("a")), .rule, .prose(AttributedString("b"))])
    }

    @Test func tablesAreTheirOwnBlock() throws {
        let text = """
            ## Context Usage

            | Category | Tokens |
            |:---------|-------:|
            | System prompt | 3.1k |
            | `Bash` tool | **12** |

            Free space: 140k
            """
        let blocks = blocks(text)
        try #require(blocks.count == 3)
        guard case .table(let table) = blocks[1] else { Issue.record("not a table: \(blocks[1])"); return }
        #expect(table.header.map(\.plainText) == ["Category", "Tokens"])
        #expect(table.rows.map { $0.map(\.plainText) } == [["System prompt", "3.1k"], ["Bash tool", "12"]])
        #expect(table.alignments == [.leading, .trailing])
        guard case .prose(let after) = blocks[2] else { Issue.record("not prose"); return }
        #expect(plain(after) == "Free space: 140k")
    }

    @Test func tableCellsKeepInlineStylingWithCodeAsAnIntent() throws {
        guard case .table(let table) = try #require(blocks("| a |\n|---|\n| `code` and **bold** |\n").first) else {
            Issue.record("not a table"); return
        }
        let cell = try #require(table.rows.first?.first)
        #expect(cell.plainText == "code and bold")
        let intents = cell.text.runs.compactMap(\.inlinePresentationIntent)
        #expect(intents.contains(.code))
        #expect(intents.contains(.stronglyEmphasized))
    }

    @Test @MainActor func tableInlineCodeIsNeutralNotAccent() throws {
        guard case .table(let table) = try #require(blocks("| a |\n|---|\n| `x` y |\n").first) else {
            Issue.record("not a table"); return
        }
        let styled = MarkdownTableView.styled(try #require(table.rows.first?.first).text)
        let code = try run("x", in: styled)
        #expect(code.runs.first?.foregroundColor == .primary)
        #expect(code.runs.first?.backgroundColor == .primary.opacity(ChipRects.opacity))
        #expect(try run(" y", in: styled).runs.first?.backgroundColor == nil)
    }

    @Test func anEscapedPipeStaysInsideItsCell() throws {
        guard case .table(let table) = try #require(blocks("| a | b |\n|---|---|\n| x \\| y | z |\n").first) else {
            Issue.record("not a table"); return
        }
        #expect(table.rows.first?.map(\.plainText) == ["x | y", "z"])
    }

    @Test func shortRowsArePaddedToTheHeaderWidth() throws {
        guard case .table(let table) = try #require(blocks("| a | b | c |\n|---|---|---|\n| 1 |\n").first) else {
            Issue.record("not a table"); return
        }
        #expect(table.rows.first?.count == 3)
    }

    @Test func aTableInsideACodeFenceStaysCode() {
        #expect(blocks("```\n| a | b |\n|---|---|\n```\n") == [.code("| a | b |\n|---|---|", language: nil)])
    }

    @Test func aTableNestedInAListIsStillATable() throws {
        let blocks = blocks("- item\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n")
        try #require(blocks.count == 2)
        guard case .table = blocks[1] else { Issue.record("not a table: \(blocks[1])"); return }
    }

    @Test(arguments: ["\r\n", "\r"])
    func crAndCRLFLineEndsParseLikeLF(newline: String) {
        let text = ["Intro", "", "| a |", "|---|", "| 1 |", "", "Outro"].joined(separator: newline)
        #expect(blocks(text) == blocks(text.replacingOccurrences(of: newline, with: "\n")))
    }

    // MARK: Inline

    @Test func inlineIntentsAndLinks() throws {
        let text = try prose("a *b* **c** ~~d~~ [e](https://example.com/x) ***f***")
        #expect(plain(text) == "a b c d e f")
        #expect(try run("b", in: text).runs.first?.inlinePresentationIntent == .emphasized)
        #expect(try run("c", in: text).runs.first?.inlinePresentationIntent == .stronglyEmphasized)
        #expect(try run("d", in: text).runs.first?.inlinePresentationIntent == .strikethrough)
        #expect(try run("e", in: text).runs.first?.link == URL(string: "https://example.com/x"))
        #expect(try run("f", in: text).runs.first?.inlinePresentationIntent == [.emphasized, .stronglyEmphasized])
        #expect(try run("a ", in: text).runs.first?.link == nil)
    }

    @Test func softBreaksAreSpacesAndHardBreaksNewlines() throws {
        #expect(plain(try prose("one\ntwo")) == "one two")
        #expect(plain(try prose("one  \ntwo")) == "one\ntwo")
    }

    @Test func codeSpansArePaddedWithThinSpacesAndTagged() throws {
        let text = try prose("run `swift build` now")
        #expect(plain(text) == "run \u{2009}swift build\u{2009} now")
        let code = try run("\u{2009}swift build\u{2009}", in: text)
        #expect(code.runs.allSatisfy { $0[InlineCodeKey.self] == true })
        #expect(code.runs.allSatisfy { $0.inlinePresentationIntent == nil })
        #expect(try run("run ", in: text).runs.allSatisfy { $0[InlineCodeKey.self] == nil })
    }

    @Test func aLinkedCodeSpanKeepsBothTheTagAndTheLink() throws {
        let code = try run("\u{2009}a.md\u{2009}", in: try prose("[`a.md`](percolator-file:a.md)"))
        #expect(code.runs.first?[InlineCodeKey.self] == true)
        #expect(code.runs.first?.link == URL(string: "percolator-file:a.md"))
    }

    @Test func anImageWithinTextShowsItsAltText() throws {
        #expect(plain(try prose("See ![the shot](https://example.com/a.png) here")) == "See the shot here")
    }

    // MARK: File images

    @Test func aParagraphThatIsOnlyAFileImageIsAnImageBlock() {
        let text = "Look:\n\n![shot](percolator-file:/tmp/a%20b.png)\n\nDone"
        #expect(blocks(text, imageScheme: TranscriptFileLinks.scheme) == [
            .prose(AttributedString("Look:")),
            .image(path: "/tmp/a b.png", caption: "shot"),
            .prose(AttributedString("Done")),
        ])
    }

    @Test func aFileImageIsProseWithoutTheScheme() throws {
        let blocks = blocks("![shot](percolator-file:a.png)")
        try #require(blocks.count == 1)
        guard case .prose(let prose) = blocks[0] else { Issue.record("not prose"); return }
        #expect(plain(prose) == "shot")
    }

    @Test func otherImagesStayProse() throws {
        let blocks = blocks("![shot](https://example.com/a.png)", imageScheme: TranscriptFileLinks.scheme)
        try #require(blocks.count == 1)
        guard case .prose = blocks[0] else { Issue.record("not prose: \(blocks[0])"); return }
    }

    /// cmark makes consecutive image lines one paragraph: each still draws as a picture.
    @Test func fileImagesOnConsecutiveLinesAreEachAnImageBlock() {
        #expect(blocks("![before](percolator-file:a.png)\n![after](percolator-file:b.png)", imageScheme: TranscriptFileLinks.scheme) == [
            .image(path: "a.png", caption: "before"),
            .image(path: "b.png", caption: "after"),
        ])
    }

    /// A file image inside text splits it: the text before and after stays prose, in order.
    @Test func aFileImageWithinTextSplitsTheParagraph() throws {
        let blocks = blocks("Intro\n\nSee ![shot](percolator-file:a.png) for *details*", imageScheme: TranscriptFileLinks.scheme)
        try #require(blocks.count == 3)
        guard case .prose(let before) = blocks[0], case .prose(let after) = blocks[2] else { Issue.record("\(blocks)"); return }
        #expect(plain(before) == "Intro\n\nSee")
        #expect(blocks[1] == .image(path: "a.png", caption: "shot"))
        #expect(plain(after) == "for details")
        #expect(try run("details", in: after).runs.first?.inlinePresentationIntent == .emphasized)
    }

    @Test func codeNextToAFileImageKeepsItsPadding() throws {
        let blocks = blocks("![shot](percolator-file:a.png) `code`", imageScheme: TranscriptFileLinks.scheme)
        try #require(blocks.count == 2)
        guard case .prose(let after) = blocks[1] else { Issue.record("\(blocks)"); return }
        #expect(plain(after) == "\u{2009}code\u{2009}")
    }

    @Test func aQuotedFileImageKeepsTheQuoteAroundIt() throws {
        let blocks = blocks("> look ![shot](percolator-file:a.png) here", imageScheme: TranscriptFileLinks.scheme)
        try #require(blocks.count == 3)
        guard case .prose(let before) = blocks[0], case .prose(let after) = blocks[2] else { Issue.record("\(blocks)"); return }
        #expect(plain(before) == "▍ look")
        #expect(plain(after) == "▍ here")
    }

    // MARK: Prose Text

    /// The `Text` is built from these parts: together they keep every character, in order, and say how to style each.
    @Test func prosePartsCoverTheRunAndCarryTheirTags() throws {
        let text = try prose("# T\n\nrun `x` and [l](https://a.b)")
        let parts = AgentMarkdown.parts(of: text)
        #expect(parts.map { plain($0.text) }.joined() == plain(text))
        #expect(parts.filter(\.code).map { plain($0.text) } == ["\u{2009}x\u{2009}"])
        #expect(parts.filter(\.link).map { plain($0.text) } == ["l"])
        #expect(parts.compactMap(\.heading) == [1])
    }

    // MARK: Cache

    @Test func theCacheParsesEachTextOnce() {
        let cache = MarkdownBlockCache(countLimit: 10)
        let first = cache.blocks("Hello *there*", imageScheme: nil)
        let second = cache.blocks("Hello *there*", imageScheme: nil)
        #expect(first == second)
        #expect(cache.parses == 1)
        _ = cache.blocks("Hello *there*", imageScheme: TranscriptFileLinks.scheme)
        _ = cache.blocks("Other", imageScheme: nil)
        #expect(cache.parses == 3)
    }
}

@Suite(.timeLimit(.minutes(1))) struct LinkHoverTests {
    private let links = [CGRect(x: 10, y: 0, width: 40, height: 16)]

    @Test func overALinkThePointingHandOffItTheIBeamOnce() {
        var hover = LinkHover()
        #expect(hover.moved(to: CGPoint(x: 2, y: 5), links: links) == nil)
        #expect(hover.moved(to: CGPoint(x: 20, y: 5), links: links) == .pointingHand)
        #expect(hover.moved(to: CGPoint(x: 30, y: 5), links: links) == .pointingHand)
        #expect(hover.moved(to: CGPoint(x: 60, y: 5), links: links) == .iBeam)
        #expect(hover.moved(to: CGPoint(x: 70, y: 5), links: links) == nil)
    }

    @Test func leavingRestoresTheArrowOnlyFromALink() {
        var hover = LinkHover()
        #expect(hover.ended() == nil)
        _ = hover.moved(to: CGPoint(x: 20, y: 5), links: links)
        #expect(hover.ended() == .arrow)
        #expect(hover.ended() == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ChipRectsTests {
    private func rect(_ x: Double, _ width: Double) -> CGRect { CGRect(x: x, y: 10, width: width, height: 16) }

    @Test func consecutiveChipRunsMergeIntoOneChip() {
        let line: [(CGRect, Bool)] = [(rect(0, 20), false), (rect(20, 2), true), (rect(22, 30), true), (rect(52, 2), true), (rect(54, 10), false)]
        #expect(ChipRects.merge(line) == [CGRect(x: 20, y: 9, width: 34, height: 18)])
    }

    @Test func separateSpansStaySeparate() {
        let line: [(CGRect, Bool)] = [(rect(0, 10), true), (rect(10, 5), false), (rect(15, 10), true)]
        #expect(ChipRects.merge(line) == [CGRect(x: 0, y: 9, width: 10, height: 18), CGRect(x: 15, y: 9, width: 10, height: 18)])
    }

    @Test func aLineWithoutCodeHasNoChips() {
        #expect(ChipRects.merge([(rect(0, 10), false)]).isEmpty)
        #expect(ChipRects.merge([]).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct ProseRendererTests {
    private func height(_ view: some View) -> Double {
        let host = NSHostingView(rootView: view.frame(width: 700))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// One interpolated `Text` of a few hundred parts collapsed to an empty line (a 100-item list rendered 14 pt high).
    @Test(arguments: [10, 100, 400])
    func aLongProseRunLaysOutWhole(items: Int) throws {
        let text = (0..<items).map { "- `item-\($0)` **plugin** \($0 * 37)" }.joined(separator: "\n")
        let prose = try prose(text)
        #expect(AgentMarkdown.parts(of: prose).count >= items * 2)
        let expected = height(SwiftUI.Text(prose).lineSpacing(AgentMarkdown.lineSpacing).fixedSize(horizontal: false, vertical: true))
        let rendered = height(ProseText(prose: prose))
        #expect(abs(rendered - expected) <= expected * 0.05, "rendered \(rendered), plain attributed text \(expected)")
    }

    /// Pixels with any coverage in `view` drawn on a clear background.
    private func coveredPixels(_ view: some View) throws -> Int {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        return stride(from: 3, to: pixels.count, by: 4).count { pixels[$0] > 0 }
    }

    private func prose(_ text: String) throws -> AttributedString {
        guard case .prose(let prose) = try #require(AgentMarkdown.parse(text, imageScheme: nil).first) else {
            throw CancellationError()
        }
        return prose
    }

    @Test func aChipIsDrawnBehindInlineCode() throws {
        let prose = try prose("aa `inline code` bb")
        let plain = try coveredPixels(AgentMarkdown.text(prose).fixedSize())
        let chipped = try coveredPixels(ProseText(prose: prose).fixedSize())
        // The chip fills the span's box (about 90 x 18 pt at scale 1); glyph coverage is the same in both.
        #expect(chipped - plain > 600, "plain \(plain), with chip \(chipped)")
    }

    @Test func theRendererRecordsWhereItDrewLinks() throws {
        let box = LinkRectBox()
        let prose = try prose("before [a link](https://example.com) after")
        _ = try coveredPixels(AgentMarkdown.text(prose).textRenderer(ProseRenderer(links: box)).fixedSize())
        let rect = try #require(box.rects.first)
        #expect(box.rects.count == 1)
        #expect(rect.minX > 20 && rect.width > 20 && rect.height > 10, "\(rect)")

        let none = LinkRectBox()
        none.rects = [.zero]
        _ = try coveredPixels(AgentMarkdown.text(try self.prose("no links")).textRenderer(ProseRenderer(links: none)).fixedSize())
        #expect(none.rects.isEmpty)
    }

    /// Past `maxInterpolatedTexts` parts the `Text` nests interpolations: the chip tags still reach the renderer.
    @Test func chipsAreDrawnInANestedText() throws {
        let prose = try prose((0..<40).map { "`code \($0)` and" }.joined(separator: " "))
        try #require(AgentMarkdown.parts(of: prose).count > AgentMarkdown.maxInterpolatedTexts)
        let plain = try coveredPixels(AgentMarkdown.text(prose).frame(width: 600).fixedSize())
        let chipped = try coveredPixels(ProseText(prose: prose).frame(width: 600).fixedSize())
        #expect(chipped - plain > 40 * 400, "plain \(plain), with chips \(chipped)")
    }

    @Test func proseWithoutCodeDrawsNoChip() throws {
        let prose = try prose("aa *bb* [cc](https://a.b)")
        let plain = try coveredPixels(AgentMarkdown.text(prose).fixedSize())
        let rendered = try coveredPixels(ProseText(prose: prose).fixedSize())
        #expect(abs(rendered - plain) < 20, "plain \(plain), rendered \(rendered)")
    }
}

/// Prose of several lines or blocks is estimated no taller than it renders: rows measured smaller than estimated near
/// the bottom pull a Jump to latest back up (`TranscriptTableBehaviourTests.newOutputDuringJumpToLatestDoesNotJitter`).
/// Not pinned here: a single line (3 pt over: `markdownLineHeight` includes line spacing) and code blocks (#558).
@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentMarkdownHeightTests {
    private func rendered(_ text: String, width: Double) -> Double {
        let host = NSHostingView(rootView: MarkdownBlock(text: text, isStreaming: false).frame(width: width))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    private static let samples = [
        "# H\n\npara",
        "- a\n- b\n  - c\n\n1. x\n2. y",
        "> quoted\n> more\n\nafter",
        "Intro:\n- a\n- b\n# Title\nText",
        "Wrapped source\nlines of one\nparagraph.\n\n- loose\n\n- list\n\n  later paragraph\n\nAfter.",
    ]

    @Test func theEstimateIsNoTallerThanTheRenderedText() {
        let texts = Self.samples + [
            TranscriptRenderTests.paragraph(7),
            TranscriptScrollBenchmark.contextMessage(tables: true),
            TranscriptScrollBenchmark.contextMessage(tables: false),
        ]
        for text in texts {
            check(text)
        }
    }

    private func check(_ text: String) {
        let estimate = RowHeightEstimator.markdown(text, width: 700)
        let height = rendered(text, width: 700)
        #expect(estimate <= height, "estimate \(estimate) > rendered \(height) for \(text.prefix(30).debugDescription)")
    }
}
