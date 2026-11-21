import CoreGraphics
import Foundation
import Testing
@testable import PercolatorUI

/// #233: a streamed chunk's new text fades in by band; settled text stays opaque, heights never animate.
@Suite(.timeLimit(.minutes(1))) struct StreamingRevealTests {
    typealias Frontier = StreamingReveal.Frontier

    static let lineOne = Frontier(top: 0, bottom: 20, trailing: 100)
    static let lineOneLonger = Frontier(top: 0, bottom: 20, trailing: 300)
    static let lineTwo = Frontier(top: 20, bottom: 40, trailing: 50)
    static let lineThree = Frontier(top: 40, bottom: 60, trailing: 80)

    @Test func frontiersOrderByLineThenTrailing() {
        #expect(Self.lineOne.isBefore(Self.lineOneLonger))
        #expect(!Self.lineOneLonger.isBefore(Self.lineOne))
        #expect(Self.lineOneLonger.isBefore(Self.lineTwo))
        #expect(!Self.lineOne.isBefore(Self.lineOne))
    }

    @Test func nothingLandedDrawsOneOpaquePass() {
        let reveal = StreamingReveal()
        #expect(reveal.passes(at: .zero) == [.init(after: nil, through: nil, alpha: 1)])
        #expect(!reveal.isAnimating(at: .zero))
    }

    @Test func aChunkFadesInAfterTheOldFrontierAndSettles() throws {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineOne, new: Self.lineTwo, at: .seconds(1))
        let start = reveal.passes(at: .seconds(1))
        #expect(start == [.init(after: nil, through: Self.lineOne, alpha: 1), .init(after: Self.lineOne, through: nil, alpha: 0)])
        let middle = reveal.passes(at: .seconds(1) + .milliseconds(100))
        try #require(middle.count == 2)
        #expect(middle[1].alpha > 0.5 && middle[1].alpha < 1, "ease-out: past half at half time")
        #expect(reveal.isAnimating(at: .seconds(1) + .milliseconds(199)))
        #expect(!reveal.isAnimating(at: .seconds(1) + .milliseconds(200)))
        #expect(reveal.passes(at: .seconds(2)) == [.init(after: nil, through: nil, alpha: 1)])
    }

    @Test func aChunkMidFadeAddsABandWithoutPoppingTheFirst() throws {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineOne, new: Self.lineTwo, at: .zero)
        reveal.land(old: Self.lineTwo, new: Self.lineThree, at: .milliseconds(50))
        let passes = reveal.passes(at: .milliseconds(50))
        try #require(passes.count == 3)
        #expect(passes.map(\.after) == [nil, Self.lineOne, Self.lineTwo])
        #expect(passes.map(\.through) == [Self.lineOne, Self.lineTwo, nil])
        #expect(passes[1].alpha > 0 && passes[1].alpha < 1)
        #expect(passes[2].alpha == 0)
        // The first band settles while the second still fades: the opaque pass reaches the second.
        let later = reveal.passes(at: .milliseconds(220))
        try #require(later.count == 2)
        #expect(later.map(\.after) == [nil, Self.lineTwo])
        #expect(later[0].through == Self.lineTwo)
    }

    @Test func aRewrapOrShrinkAddsNothing() {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineTwo, new: Self.lineOneLonger, at: .zero)
        reveal.land(old: Self.lineTwo, new: Self.lineTwo, at: .zero)
        reveal.land(old: nil, new: Self.lineTwo, at: .zero)
        reveal.land(old: Self.lineTwo, new: nil, at: .zero)
        #expect(reveal.bands.isEmpty)
    }

    /// A version that went back to a prefix (the text shrank) and grew again: a band after the new old frontier
    /// can't be ordered with it, so it goes opaque.
    @Test func bandsPastAShrunkFrontierAreDropped() {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineTwo, new: Self.lineThree, at: .zero)
        reveal.land(old: Self.lineOne, new: Self.lineThree, at: .milliseconds(10))
        #expect(reveal.bands.map(\.after) == [Self.lineOne])
    }

    /// A rewrap or shrink ending the text before a fading band's start: that band has nothing left to fade.
    @Test func aShrinkDropsTheBandsPastTheNewEnd() {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineOne, new: Self.lineTwo, at: .zero)
        reveal.land(old: Self.lineTwo, new: Self.lineThree, at: .milliseconds(10))
        reveal.land(old: Self.lineThree, new: Self.lineOneLonger, at: .milliseconds(20))
        #expect(reveal.bands.map(\.after) == [Self.lineOne], "the band after line two is past the new end")
    }

    @Test func settlingDropsFinishedBands() {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineOne, new: Self.lineTwo, at: .zero)
        reveal.land(old: Self.lineTwo, new: Self.lineThree, at: .milliseconds(100))
        reveal.settle(at: .milliseconds(250))
        #expect(reveal.bands.map(\.after) == [Self.lineTwo])
    }

    @Test func aPassSpansOnlyItsLines() {
        let opaque = StreamingReveal.Pass(after: nil, through: Self.lineOne, alpha: 1)
        let band = StreamingReveal.Pass(after: Self.lineOne, through: Self.lineTwo, alpha: 0.5)
        let last = StreamingReveal.Pass(after: Self.lineTwo, through: nil, alpha: 0)
        #expect(opaque.touches(top: 0, bottom: 10) && !opaque.touches(top: 25, bottom: 30))
        #expect(band.touches(top: 0, bottom: 20) && band.touches(top: 25, bottom: 30) && !band.touches(top: 41, bottom: 60))
        #expect(!last.touches(top: 0, bottom: 19) && last.touches(top: 20, bottom: 30))
    }

    @Test func chunksFasterThanTheFadeKeepAtMostMaxBands() {
        var reveal = StreamingReveal(duration: .seconds(10))
        for index in 0 ..< 20 {
            let old = Frontier(top: Double(index) * 20, bottom: Double(index + 1) * 20, trailing: 10)
            let new = Frontier(top: Double(index + 1) * 20, bottom: Double(index + 2) * 20, trailing: 10)
            reveal.land(old: old, new: new, at: .milliseconds(index))
        }
        #expect(reveal.bands.count == StreamingReveal.maxBands)
        #expect(reveal.bands.first?.after.top == 240.0, "the oldest went opaque")
    }

    @Test func resetShowsEverythingOpaque() {
        var reveal = StreamingReveal(duration: .milliseconds(200))
        reveal.land(old: Self.lineOne, new: Self.lineTwo, at: .zero)
        reveal.reset()
        #expect(reveal.passes(at: .zero) == [.init(after: nil, through: nil, alpha: 1)])
    }

    @Test func throughAndAfterSplitTheRowAtTheFrontier() {
        
        let through = Self.lineTwo.through, after = Self.lineTwo.after
        func inside(_ rects: [CGRect], _ point: CGPoint) -> Bool { rects.contains { $0.contains(point) } }
        for point in [CGPoint(x: 390, y: 5), CGPoint(x: -20, y: 30), CGPoint(x: 10, y: 30)] {
            #expect(inside(through, point) && !inside(after, point))
        }
        for point in [CGPoint(x: 60, y: 30), CGPoint(x: 900, y: 30), CGPoint(x: -20, y: 45)] {
            #expect(inside(after, point) && !inside(through, point))
        }
    }

    // MARK: Frontier of a real layout

    static let context = TranscriptLayoutContext(width: 300, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func layout(_ text: String, streaming: Bool = true) throws -> RowLayout {
        TranscriptLayoutBuilder.layout(
            .text(id: "r", text: text, isStreaming: streaming), version: 1, context: context,
            pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 10))
    }

    @Test func aLongerLastLineMovesTheFrontierAlongIt() throws {
        let short = try Self.layout("Hello").revealFrontier(shown: { _ in true }, y: { $0 })
        let long = try Self.layout("Hello there").revealFrontier(shown: { _ in true }, y: { $0 })
        let shortFrontier = try #require(short), longFrontier = try #require(long)
        #expect(abs(shortFrontier.bottom - longFrontier.bottom) <= Frontier.lineTolerance)
        #expect(shortFrontier.isBefore(longFrontier))
    }

    @Test func aNewParagraphMovesTheFrontierDown() throws {
        let one = try #require(try Self.layout("First paragraph.").revealFrontier(shown: { _ in true }, y: { $0 }))
        let two = try #require(try Self.layout("First paragraph.\n\nSecond.").revealFrontier(shown: { _ in true }, y: { $0 }))
        #expect(two.top >= one.bottom)
        #expect(one.isBefore(two))
    }

    @Test func aRuleWithoutTextEndsTheFrontierAcrossTheWidth() throws {
        let row = try Self.layout("Above\n\n---", streaming: false)
        #expect(row.pieces.last?.layout.texts.isEmpty == true, "the rule is a piece without text")
        let frontier = try #require(row.revealFrontier(shown: { _ in true }, y: { $0 }))
        #expect(frontier.trailing == Self.context.width)
    }

    @Test func nothingShownHasNoFrontier() throws {
        #expect(try Self.layout("Hello").revealFrontier(shown: { _ in false }, y: { $0 }) == nil)
    }
}
