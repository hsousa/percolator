import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// #1712: a sent prompt's Markdown inside its bubble.
@Suite(.timeLimit(.minutes(1))) struct PromptMarkdownLayoutTests {
    typealias Prompts = PromptRowLayoutTests
    typealias Metrics = PromptBubbleMetrics

    private func piece(_ text: String) throws -> PieceLayout {
        try #require(try Prompts.layout(Prompts.prompt(text)).pieces.first?.layout)
    }

    private func boxes(_ piece: PieceLayout) -> [CGRect] {
        piece.decorations.compactMap { if case .fill(let rect, _, .code) = $0 { rect } else { nil } }
    }

    private func bars(_ piece: PieceLayout) -> [CGRect] {
        piece.decorations.compactMap { if case .thoughtBar(let rect) = $0 { rect } else { nil } }
    }

    private func copied(_ row: RowLayout) throws -> String {
        let map = RowTextMap(row, expansion: [:])
        return map.string(for: try #require(map.all()))
    }

    @Test func inlineStylesDrawInOneTextWithACodeChip() throws {
        let row = try Prompts.layout(Prompts.prompt("a **b** *c* ~~d~~ `e`"))
        let texts = try #require(row.pieces.first).layout.texts
        #expect(texts.count == 1)
        let text = try #require(texts.first).layout
        func traits(_ word: String) throws -> CTFontSymbolicTraits {
            let at = (text.string.string as NSString).range(of: word).location
            return CTFontGetSymbolicTraits(text.string.attribute(TranscriptText.fontKey, at: at, effectiveRange: nil) as! CTFont)  // swiftlint:disable:this force_cast
        }
        #expect(try traits("b").contains(.traitBold))
        #expect(try traits("c").contains(.traitItalic))
        #expect(text.strikes.count == 1)
        let chip = try #require(text.chips.first)
        #expect(text.chips.count == 1)
        let bubble = try #require(Prompts.bubbles(row).first)
        #expect(chip.maxX <= bubble.width - 2 * Metrics.horizontalPadding + 0.5, "the bubble hugs the chip's padding too")
        #expect(row.regions.first?.text == "a b c d e")
        #expect(try copied(row) == "a b c d e")
    }

    /// Plain lines around a list keep their line pitch, a blank line included.
    @Test func aListStacksUnderItsLeadLine() throws {
        let row = try Prompts.layout(Prompts.prompt("Do:\n\n- one\n  - two\n10. three\n\nend"))
        let texts = try #require(row.pieces.first).layout.texts
        #expect(texts.map(\.role) == [.body, .marker, .body, .marker, .body, .marker, .body, .body])
        #expect(texts[3].origin.x > texts[1].origin.x, "nested further in")
        #expect(texts[5].origin.x == texts[1].origin.x)
        let plain = try piece((1 ... 7).map { "line \($0)" }.joined(separator: "\n"))
        let bottom = try #require(texts.last)
        #expect(abs(bottom.origin.y + bottom.layout.height - (plain.height - Metrics.verticalPadding)) < 3, "seven lines tall")
        for index in [1, 3, 5] {
            let marker = try #require(texts[index].layout.lines.first), line = try #require(texts[index + 1].layout.lines.first)
            #expect(near(texts[index].origin.y + marker.origin.y, texts[index + 1].origin.y + line.origin.y), "on one baseline")
        }
        #expect(row.regions.first?.text == "Do:\n\n• one\n• two\n10. three\n\nend")
        #expect(try copied(row) == "Do:\n\n• one\n• two\n10. three\n\nend", "each marker before its own item")
    }

    /// CoreText breaks after a `/`: at every width the command stays on one line.
    @Test func aCommandWrapsWhole() {
        let blocks = PromptMarkdown.blocks(text: "please run /ptr:done")
        var wrapped = false
        for width in stride(from: 80.0, to: 160, by: 1) {
            let text = PromptMarkdownLayout(blocks, width: width, context: Prompts.context).texts[0].layout
            let string = text.string.string as NSString
            let lines = text.lines.map { string.substring(with: $0.range) }
            #expect(lines.last?.contains("/ptr:done") == true, "\(width): \(lines)")
            wrapped = wrapped || lines.count > 1
        }
        #expect(wrapped)
    }

    /// One marker among other lines: still right before its own item.
    @Test func aSingleItemCopiesInOrder() throws {
        #expect(try copied(try Prompts.layout(Prompts.prompt("Do:\n- one"))) == "Do:\n• one")
        #expect(try copied(try Prompts.layout(Prompts.prompt("Do:\n- "))) == "Do:\n•")
    }

    /// Code boxes ask for their own code's width, however many there are.
    @Test func codeBlocksDoNotWidenTheBubble() throws {
        let line = "a longer line than any of the code blocks below it"
        let plain = try #require(Prompts.bubbles(try Prompts.layout(Prompts.prompt(line))).first)
        let coded = try #require(Prompts.bubbles(try Prompts.layout(Prompts.prompt(line + String(repeating: "\n```\nx\n```", count: 3)))).first)
        #expect(near(coded.width, plain.width))
        let text = "wide wide wide wide code"
        let piece = try piece("```\n\(text)\n```")
        let code = try #require(piece.texts.first)
        #expect(near(try #require(boxes(piece).first).width, PromptLayout.inkWidth(code.layout) + 2 * PromptMarkdownLayout.codePadding))
    }

    @Test func anItemStartingWithCodeKeepsItsMarkerOnTheBaseline() throws {
        let texts = try piece("- `a` b").texts
        try #require(texts.count == 2)
        let marker = try #require(texts[0].layout.lines.first), line = try #require(texts[1].layout.lines.first)
        #expect(near(texts[0].origin.y + marker.origin.y, texts[1].origin.y + line.origin.y))
        #expect(texts[0].origin.y >= Metrics.verticalPadding - 0.001)
    }

    @Test func aFenceIsABoxAsWideAsTheBubblesText() throws {
        let row = try Prompts.layout(Prompts.prompt("a longer line than the code is\n```swift\nlet a = 1\n```\nb"))
        let piece = try #require(row.pieces.first).layout
        let box = try #require(boxes(piece).first), bubble = try #require(Prompts.bubbles(row).first)
        #expect(boxes(piece).count == 1)
        #expect(near(box.minX, Metrics.horizontalPadding))
        #expect(near(box.width, bubble.width - 2 * Metrics.horizontalPadding))
        let code = try #require(piece.texts.first { $0.layout.string.string == "let a = 1" })
        #expect(box.contains(CGRect(x: code.origin.x, y: code.origin.y, width: 1, height: code.layout.height)))
        #expect(code.layout.lines.flatMap(\.runs).contains { $0.role == .keyword }, "highlighted by its language")
        #expect(piece.texts.allSatisfy { $0.role == .body })
    }

    /// Never a sideways scroller: the bubble's clamp and fade cut plain content only.
    @Test func longCodeWrapsInsideTheBubble() throws {
        let row = try Prompts.layout(Prompts.prompt("```\n" + String(repeating: "word ", count: 80) + "\n```"))
        let piece = try #require(row.pieces.first).layout
        #expect(try #require(piece.texts.first).layout.lines.count > 1)
        #expect(!piece.decorations.contains { if case .clip = $0 { true } else { false } })
        #expect(try #require(Prompts.bubbles(row).first).width <= 700 * Metrics.widthFraction + 0.5)
    }

    @Test func quoteLinesShareOneBarPerLevel() throws {
        let piece = try piece("> a\n> - b\n>> c\n\nd\n> e")
        #expect(bars(piece).count == 3)
        let outer = try #require(bars(piece).first), inner = bars(piece)[1], c = piece.texts[3]
        #expect(outer.maxY >= c.origin.y + c.layout.height - 0.001, "through all three lines")
        #expect(inner.minX > outer.minX && near(inner.minY, c.origin.y))
        #expect(piece.texts[0].layout.lines[0].runs.allSatisfy { $0.role == .secondary })
        #expect(piece.texts[4].layout.lines.last?.runs.allSatisfy { $0.role == .primary } == true)
    }

    /// Both states hold the formatted text; the collapsed one's boxes sit in the piece that fades.
    @Test func aTallFormattedPromptIsClamped() throws {
        let row = try Prompts.layout(Prompts.prompt("```\n" + (1 ... 40).map { "line \($0)" }.joined(separator: "\n") + "\n```"))
        let clamped = try #require(row.pieces.first { $0.clipHeight != nil }?.layout)
        let expanded = try #require(row.pieces.first { $0.expandedOnly }?.layout)
        #expect(boxes(clamped).count == 1 && boxes(expanded).count == 1)
        #expect(clamped.decorations.contains { if case .fade = $0 { true } else { false } })
        #expect(expanded.height > Metrics.clampHeight + 100)
    }

    @Test func anEmptyFenceAndItemStillShow() throws {
        #expect(boxes(try piece("```\n```")).first.map { $0.height > 10 } == true)
        #expect(try piece("- ").texts.map(\.role) == [.marker])
    }
}
