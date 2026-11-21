import Foundation
import Testing
@testable import PercolatorUI

/// The transcript's type scale (#660): prose 15/23 at the design size, spacing a ratio of the body size that stops
/// growing at accessibility sizes, the prose width growing with the body so the line length holds.
@Suite(.timeLimit(.minutes(1))) struct TranscriptTypeTests {
    @Test func proseIsDesignedAt15PointsOn23PointLines() {
        #expect(TranscriptType.designBodySize == 15)
        #expect(TranscriptType.lineSpacing(bodySize: 15) == 5)
        #if os(macOS)
        #expect(TranscriptType.defaultBodySize == 15)
        #else
        #expect(TranscriptType.defaultBodySize == 17)
        #endif
    }

    @Test func gapsMatchTheDesignAtItsSize() {
        let body = TranscriptType.designBodySize
        #expect(TranscriptType.space(.paragraph, bodySize: body) == 17)
        #expect(TranscriptType.space(.beforeHeading, bodySize: body) == 29)
        #expect(TranscriptType.space(.afterHeading, bodySize: body) == 11)
        #expect(TranscriptType.space(.item, bodySize: body) == 11)
        // Inside one `Text` the gap line sits between two line spacings: together they make the same space.
        for gap in [ProseGap.paragraph, .beforeHeading] {
            #expect(TranscriptType.gapLineHeight(gap, bodySize: body) + 2 * TranscriptType.lineSpacing(bodySize: body)
                == TranscriptType.space(gap, bodySize: body))
        }
        #expect(TranscriptType.gapLineHeight(.afterHeading, bodySize: body) == 1)
    }

    @Test func spacingScalesWithTheBodySizeUpToTheCap() {
        #expect(TranscriptType.lineSpacing(bodySize: 21) == 7)
        #expect(abs(TranscriptType.space(.paragraph, bodySize: 21) - 23.8) < 1e-9)
        let cap = TranscriptType.maxSpacingBodySize
        #expect(TranscriptType.lineSpacing(bodySize: 53) == TranscriptType.lineSpacing(bodySize: cap))
        #expect(TranscriptType.space(.beforeHeading, bodySize: 53) == TranscriptType.space(.beforeHeading, bodySize: cap))
        #expect(abs(TranscriptType.gapFontSize(.paragraph, bodySize: 15) * 1.2 - TranscriptType.gapLineHeight(.paragraph, bodySize: 15)) < 1e-9)
    }

    @Test func headingsAndInlineCodeAreSizedFromTheBody() {
        #expect([1, 2, 3, 6].map { TranscriptType.headingSize(level: $0, bodySize: 15) } == [23, 18, 15, 15])
        #expect(TranscriptType.headingSize(level: 1, bodySize: 30) == 46)
        #expect(TranscriptType.inlineCodeSize(bodySize: 15) == 14)
    }

    @Test func theProseWidthKeepsItsLineLengthAtLargerSizes() {
        let cap = Double(ContentWidth.prose)
        #expect(TranscriptType.proseWidth(bodySize: 15) == cap)
        #expect(TranscriptType.proseWidth(bodySize: 12) == cap, "never narrower")
        #expect(TranscriptType.proseWidth(bodySize: 30) == 2 * cap, "not capped with the spacing")
    }
}

/// Code colours read on the code block in both appearances (#660).
@Suite(.timeLimit(.minutes(1))) struct SyntaxPaletteTests {
    @Test func contrastIsWCAGs() {
        #expect(RGB.contrast(RGB(0xFFFFFF), RGB(0x000000)) == 21)
        #expect(RGB.contrast(RGB(0x777777), RGB(0x777777)) == 1)
        #expect(abs(RGB.contrast(RGB(0x767676), RGB(0xFFFFFF)) - 4.54) < 0.01)
    }

    /// Equal by value (the built `Color` is a dynamic one, unequal per build), and the palette's colour is built once, so
    /// highlighted text compares equal across highlights.
    @Test func appearanceColoursCompareByValueAndBuildTheirColourOnce() {
        #expect(AppearanceColor(light: 0x010203, dark: 0x040506) == AppearanceColor(light: 0x010203, dark: 0x040506))
        #expect(AppearanceColor(light: 0x010203, dark: 0x040506) != AppearanceColor(light: 0x010203, dark: 0x040507))
        #expect(SyntaxPalette.string.color == SyntaxPalette.string.color)
    }

    @Test(arguments: [false, true])
    func everyColourReadsOnTheCodeFill(dark: Bool) {
        let fill = SyntaxPalette.fill.value(dark: dark)
        for colour in SyntaxPalette.foregrounds {
            let ratio = RGB.contrast(colour.value(dark: dark), fill)
            #expect(ratio >= SyntaxPalette.minimumContrast, "\(colour) on \(fill): \(ratio)")
        }
    }

    @Test func everyCodeKindHasAPaletteColour() {
        let kinds: [HighlightKind] = [.keyword, .string, .comment, .number, .function, .type, .property, .constant]
        for kind in kinds { #expect(HighlightedText.syntaxColor(for: kind) != nil, "\(kind)") }
        for kind in [HighlightKind.added, .removed, .operatorSymbol, .punctuation, .plain] {
            #expect(HighlightedText.syntaxColor(for: kind) == nil, "\(kind)")
        }
        // Strings are never the error red they were.
        let string = SyntaxPalette.string.light
        #expect(string.green > string.red)
        let lights = [SyntaxPalette.keyword, SyntaxPalette.string, SyntaxPalette.function, SyntaxPalette.type].map(\.light)
        #expect(lights.indices.allSatisfy { index in !lights[..<index].contains(lights[index]) }, "distinct")
    }
}

/// Gaps between prose blocks joined in one `Text` know the headings around them (#660), and a stream joins them the
/// same way the finished parse does.
@Suite(.timeLimit(.minutes(1))) struct ProseGapTests {
    private func gaps(_ text: String) -> [ProseGap] {
        guard case .prose(let rows)? = AgentMarkdown.parse(text, imageScheme: nil).first else { return [] }
        return rows.flatMap { row in row.text.runs[GapKey.self].compactMap { gap, _ in gap } }
    }

    @Test func aHeadingTakesTheLargerGapAboveAndTheSmallerBelow() {
        #expect(gaps("one\n\ntwo") == [.paragraph])
        #expect(gaps("intro\n\n# Title\n\nbody") == [.beforeHeading, .afterHeading])
        #expect(gaps("# One\n## Two") == [.beforeHeading], "above the second heading wins")
        #expect(gaps("just one") == [])
    }

    @Test func aStreamJoinsGapsAsTheParseDoes() {
        let head = AgentMarkdown.parse("intro", imageScheme: nil)
        let tail = AgentMarkdown.parse("# Title", imageScheme: nil)
        #expect(AgentMarkdown.joined(head, tail) == AgentMarkdown.parse("intro\n\n# Title", imageScheme: nil))
        let after = AgentMarkdown.parse("body", imageScheme: nil)
        #expect(AgentMarkdown.joined(tail, after) == AgentMarkdown.parse("# Title\n\nbody", imageScheme: nil))
    }

    @Test func aGapLineIsItsOwnPartOfTheText() {
        guard case .prose(let rows)? = AgentMarkdown.parse("a\n\nb", imageScheme: nil).first else {
            Issue.record("no prose")
            return
        }
        let parts = AgentMarkdown.parts(of: rows[0].text)
        #expect(parts.compactMap(\.gap) == [.paragraph])
        #expect(parts.filter { $0.gap != nil }.map { String($0.text.characters) } == ["\n"])
    }
}
