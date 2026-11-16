import CoreText
import Foundation
import Testing
@testable import PercolatorUI

/// #732: the CoreText engine's geometry (ADR 0014), pure: no views.
@Suite(.timeLimit(.minutes(1))) struct TextLayoutTests {
    static let fonts = TranscriptFonts.make(bodySize: 14)

    static func plain(_ text: String) -> NSAttributedString {
        TranscriptText.attributed(AttributedString(text), fonts: fonts)
    }

    static let long = String(repeating: "lorem ipsum dolor sit amet ", count: 20)

    @Test func linesWrapAtTheWidthAndAllStartAtX() throws {
        let layout = TextLayout(Self.plain(Self.long), x: 37.5, width: 200, lineSpacing: 5)
        try #require(layout.lines.count > 3)
        #expect(layout.lines.allSatisfy { Double($0.origin.x) == 37.5 }, "hanging indent: every wrapped line at x, exactly")
        #expect(layout.lines.allSatisfy { $0.width <= 200 + 0.5 })
        let wider = TextLayout(Self.plain(Self.long), x: 0, width: 400, lineSpacing: 5)
        #expect(wider.lines.count < layout.lines.count)
    }

    @Test func heightIsTheLastLinesBottomAndLinesAreSpaced() throws {
        let layout = TextLayout(Self.plain(Self.long), x: 0, width: 200, lineSpacing: 5)
        let last = try #require(layout.lines.last)
        #expect(layout.height == Double(last.origin.y) + last.descent + last.leading)
        try #require(layout.lines.count > 1)
        let first = layout.lines[0], second = layout.lines[1]
        #expect(Double(first.origin.y) == first.ascent, "the first baseline sits one ascent down")
        #expect(abs(second.top - (first.bottom + 5)) < 0.001)
        #expect(TextLayout(Self.plain(""), x: 0, width: 200, lineSpacing: 5).height == 0)
    }

    @Test func aHardBreakStartsANewLine() throws {
        let layout = TextLayout(Self.plain("one\ntwo"), x: 0, width: 400, lineSpacing: 0)
        try #require(layout.lines.count == 2)
        #expect(layout.lines[1].range.location == 4)
    }

    @Test func chipRectsCoverEachCodeSpanOnItsLine() throws {
        let text = AgentMarkdown.parse("Run `make test` then `ls` now", imageScheme: nil)
        guard case .prose(let rows)? = text.first else { Issue.record("expected prose"); return }
        let layout = TextLayout(TranscriptText.attributed(rows[0].text, fonts: Self.fonts), x: 10, width: 600, lineSpacing: 5)
        try #require(layout.chips.count == 2, "thin-space padded runs merge into one chip per span")
        let line = try #require(layout.lines.first)
        let chip = layout.chips[0]
        #expect(chip.minX > 10 && chip.maxX < 10 + line.width)
        #expect(chip.minY < line.origin.y - line.ascent + 1 && chip.maxY > line.origin.y)
        #expect(layout.chips[1].minX > chip.maxX)
    }

    @Test func linksHitTestByPoint() throws {
        let url = try #require(URL(string: "https://example.com"))
        var text = AttributedString("see ")
        var link = AttributedString("the site")
        link.link = url
        text += link + AttributedString(" for more")
        let layout = TextLayout(TranscriptText.attributed(text, fonts: Self.fonts), x: 0, width: 600, lineSpacing: 5)
        let rect = try #require(layout.links.first?.rect)
        #expect(layout.links.count == 1)
        #expect(layout.link(at: CGPoint(x: rect.midX, y: rect.midY)) == url)
        #expect(layout.link(at: CGPoint(x: 1, y: rect.midY)) == nil)
        #expect(layout.lines[0].runs.contains { $0.role == .link })
    }

    /// A link over two styles (plain then bold) is two runs: one link rect covering both.
    @Test func aLinkOverTwoRunsIsOneLink() throws {
        let blocks = AgentMarkdown.parse("see [the **bold** site](https://example.com) now", imageScheme: nil)
        guard case .prose(let rows)? = blocks.first else { Issue.record("expected prose"); return }
        let layout = TextLayout(TranscriptText.attributed(rows[0].text, fonts: Self.fonts), x: 0, width: 600, lineSpacing: 5)
        try #require(layout.links.count == 1)
        let link = layout.links[0]
        #expect((layout.string.string as NSString).substring(with: link.range) == "the bold site")
        #expect(layout.lines[0].runs.filter { $0.role == .link }.count > 1, "several runs, one link")
    }

    /// A code span in a heading is mono at the heading's size, semibold.
    @Test func codeInAHeadingTakesTheHeadingSize() throws {
        let blocks = AgentMarkdown.parse("# Use `make`", imageScheme: nil)
        guard case .prose(let rows)? = blocks.first else { Issue.record("expected prose"); return }
        let string = TranscriptText.attributed(rows[0].text, fonts: Self.fonts)
        let code = (string.string as NSString).range(of: "make")
        let font = string.attribute(TranscriptText.fontKey, at: code.location, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
        #expect(Double(CTFontGetSize(font)) == TranscriptType.headingSize(level: 1, bodySize: 14))
        #expect(CTFontGetSymbolicTraits(font).contains(.traitMonoSpace))
        #expect(string.attribute(.transcriptChip, at: code.location, effectiveRange: nil) as? Bool == true)
    }

    @Test func indexAtAPointAndSelectionRectsAcrossAWrap() throws {
        let layout = TextLayout(Self.plain(Self.long), x: 20, width: 200, lineSpacing: 5)
        try #require(layout.lines.count > 1)
        let second = layout.lines[1]
        #expect(layout.index(at: CGPoint(x: 0, y: second.origin.y)) == second.range.location, "left of a line: its start")
        #expect(layout.index(at: CGPoint(x: 0, y: -50)) == 0)
        #expect(layout.index(at: CGPoint(x: 999, y: layout.height + 50)) == layout.length)
        let range = NSRange(location: second.range.location - 3, length: 6)
        let rects = layout.rects(for: range)
        try #require(rects.count == 2, "one rect per line the range touches")
        #expect(Double(rects[1].minX) == 20)
        #expect(rects[0].maxX > rects[1].maxX)
        #expect(layout.rects(for: NSRange(location: 0, length: 0)).isEmpty)
    }

    @Test func largerBodySizesLayOutTaller() {
        let big = TranscriptFonts.make(bodySize: 20)
        let small = TextLayout(Self.plain(Self.long), x: 0, width: 300, lineSpacing: 5)
        let large = TextLayout(TranscriptText.attributed(AttributedString(Self.long), fonts: big), x: 0, width: 300, lineSpacing: 5)
        #expect(large.height > small.height)
    }

    @Test func headingsAndEmphasisTakeTheirFonts() throws {
        let blocks = AgentMarkdown.parse("# Title\n\nsome **bold** and *it*", imageScheme: nil)
        guard case .prose(let rows)? = blocks.first else { Issue.record("expected prose"); return }
        let string = TranscriptText.attributed(rows[0].text, fonts: Self.fonts)
        let titleFont = try #require(string.attribute(.init(kCTFontAttributeName as String), at: 0, effectiveRange: nil))
        #expect(Double(CTFontGetSize(titleFont as! CTFont)) == TranscriptType.headingSize(level: 1, bodySize: 14))  // swiftlint:disable:this force_cast
        let bold = (string.string as NSString).range(of: "bold")
        let boldFont = string.attribute(.init(kCTFontAttributeName as String), at: bold.location, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
        #expect(CTFontGetSymbolicTraits(boldFont).contains(.traitBold))
    }

    static func prose(_ markdown: String) throws -> NSAttributedString {
        let blocks = AgentMarkdown.parse(markdown, imageScheme: nil)
        guard case .prose(let rows)? = blocks.first else { throw ProseMissing() }
        return TranscriptText.attributed(rows[0].text, fonts: fonts)
    }

    struct ProseMissing: Error {}

    static func font(_ string: NSAttributedString, at text: String) -> CTFont {
        let range = (string.string as NSString).range(of: text)
        return string.attribute(TranscriptText.fontKey, at: range.location, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
    }

    /// Emphasis inside a heading or a code span keeps its trait, as the SwiftUI `Text` draws it.
    @Test func emphasisInsideHeadingsAndCodeKeepsItsTraits() throws {
        let heading = try Self.prose("# Title *v2*")
        let italic = Self.font(heading, at: "v2")
        #expect(CTFontGetSymbolicTraits(italic).contains(.traitItalic))
        #expect(Double(CTFontGetSize(italic)) == TranscriptType.headingSize(level: 1, bodySize: 14))
        let code = try Self.prose("run **`make`** now")
        let boldCode = Self.font(code, at: "make")
        #expect(CTFontGetSymbolicTraits(boldCode).contains(.traitBold))
        #expect(CTFontGetSymbolicTraits(boldCode).contains(.traitMonoSpace))
    }

    /// Strikethrough draws a line through its runs (CoreText draws none itself): one rect per run, across its x span,
    /// between the baseline and the line top.
    @Test func strikethroughRunsGetAStrike() throws {
        let layout = TextLayout(try Self.prose("keep ~~gone~~ kept"), x: 10, width: 600, lineSpacing: 5)
        try #require(layout.strikes.count == 1)
        let strike = layout.strikes[0], line = layout.lines[0]
        let gone = (layout.string.string as NSString).range(of: "gone")
        let start = 10 + CTLineGetOffsetForStringIndex(line.line, gone.location, nil)
        let end = 10 + CTLineGetOffsetForStringIndex(line.line, NSMaxRange(gone), nil)
        #expect(abs(strike.rect.minX - start) < 0.5 && abs(strike.rect.maxX - end) < 0.5)
        #expect(strike.rect.minY > line.top && strike.rect.maxY < line.origin.y)
        #expect(strike.rect.height > 0)
        #expect(strike.role == .primary)
        #expect(TextLayout(Self.plain("plain"), x: 0, width: 600, lineSpacing: 5).strikes.isEmpty)
    }

    /// A link over runs of different fonts (a code span inside it) on one line is still one link.
    @Test func aLinkOverMixedFontsOnOneLineIsOneLink() throws {
        let layout = TextLayout(try Self.prose("see [the `make` docs](https://example.com) now"), x: 0, width: 600, lineSpacing: 5)
        try #require(layout.links.count == 1)
        #expect((layout.string.string as NSString).substring(with: layout.links[0].range).contains("docs"))
    }

    /// A link wrapped over two lines is one link per line (each its own rect).
    @Test func aWrappedLinkIsOneLinkPerLine() throws {
        let url = try #require(URL(string: "https://example.com"))
        var link = AttributedString(Self.long)
        link.link = url
        let layout = TextLayout(TranscriptText.attributed(link, fonts: Self.fonts), x: 0, width: 200, lineSpacing: 5)
        #expect(layout.links.count == layout.lines.count)
    }

    /// A point in the spacing between two lines goes to the nearer one; a point right of a line ending in a hard break
    /// stays before the break.
    @Test func indexInTheGapGoesToTheNearerLineAndStopsBeforeABreak() throws {
        let layout = TextLayout(Self.plain(Self.long), x: 0, width: 200, lineSpacing: 10)
        try #require(layout.lines.count > 1)
        let first = layout.lines[0], second = layout.lines[1]
        #expect(layout.index(at: CGPoint(x: 0, y: first.bottom + 1)) == first.range.location, "just under line 1: line 1")
        #expect(layout.index(at: CGPoint(x: 0, y: second.top - 1)) == second.range.location, "just over line 2: line 2")
        let broken = TextLayout(Self.plain("one\ntwo"), x: 0, width: 400, lineSpacing: 0)
        #expect(broken.index(at: CGPoint(x: 300, y: broken.lines[0].origin.y)) == 3, "before the newline, not past it")
        #expect(broken.index(at: CGPoint(x: 300, y: broken.lines[1].origin.y)) == 7)
    }
}
