import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import PercolatorUI

/// #987: what both drawn cells decide when they show a layout (`StreamingReveal.landing`/`land`), and the prompt
/// spring's start for a UIKit layer (anchored at its centre).
@Suite(.timeLimit(.minutes(1))) struct TranscriptCellRevealTests {
    typealias Gate = StreamingReveal.Gate

    static let context = StreamingRevealTests.context
    static let short = "Hello there."
    static let longer = "Hello there.\n\nA second paragraph arrives."
    static let tall = (1 ... 12).map { "Paragraph \($0) of a reply that lands whole." }.joined(separator: "\n\n")

    static func layout(_ text: String, streaming: Bool = true, version: Int = 1, id: String = "r",
                       context: TranscriptLayoutContext = Self.context) -> RowLayout {
        TranscriptLayoutBuilder.layout(.text(id: id, text: text, isStreaming: streaming), version: version, context: context,
                                       pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 10))
    }

    static func shown(_ layout: RowLayout) -> StreamingReveal.Shown {
        StreamingReveal.Shown(layout: layout, expansion: [:], drawn: [:])
    }

    @Test func aNewerVersionOfAStreamingRowLandsAfterWhatWasShown() throws {
        let one = Self.layout(Self.short), two = Self.layout(Self.longer, version: 2)
        let landing = try #require(StreamingReveal.landing(of: two, expansion: [:], shown: Self.shown(one), gate: Gate()))
        #expect(landing.old == StreamingReveal.frontier(of: one, drawn: [:]))
        #expect(landing.oldLength == one.drawnTextLength)
        #expect(!landing.whole)
        var reveal = StreamingReveal()
        reveal.land(landing, layout: two, drawn: [:], at: .seconds(1))
        #expect(reveal.isAnimating(at: .seconds(1)))
        let top = try #require(landing.old?.top)
        let dirty = reveal.dirtyRect(in: CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(dirty == CGRect(x: 0, y: top, width: 300, height: 200 - top), "from the old last line down: \(dirty)")
    }

    @Test func theSameVersionAgainKeepsTheBands() {
        let one = Self.layout(Self.short)
        #expect(StreamingReveal.landing(of: one, expansion: [:], shown: Self.shown(one), gate: Gate()) == .init(old: nil))
    }

    /// Every band goes opaque: the reveal off (motion off, a catch-up's row), Reduce Motion, another width, an expansion
    /// change, a row that wasn't streaming.
    @Test func whatIsNotAStreamedChunkDrawsAsLaidOut() {
        let one = Self.layout(Self.short), two = Self.layout(Self.longer, version: 2)
        let shown = Self.shown(one)
        #expect(StreamingReveal.landing(of: two, expansion: [:], shown: shown, gate: Gate(revealsStreaming: false)) == nil)
        #expect(StreamingReveal.landing(of: two, expansion: [:], shown: shown, gate: Gate(reduceMotion: true)) == nil)
        let wider = TranscriptLayoutContext(width: 400, bodySize: Self.context.bodySize, linkingFiles: false)
        #expect(StreamingReveal.landing(of: Self.layout(Self.longer, version: 2, context: wider), expansion: [:], shown: shown,
                                        gate: Gate()) == nil)
        #expect(StreamingReveal.landing(of: two, expansion: ["x": true], shown: shown, gate: Gate()) == nil)
        let finished = Self.shown(Self.layout(Self.short, streaming: false))
        #expect(StreamingReveal.landing(of: two, expansion: [:], shown: finished, gate: Gate()) == nil)
    }

    /// A row shown anew: history draws as laid out; a reply that entered live lands whole and sweeps when it is tall,
    /// and draws at once when it would only fade.
    @Test func aRowShownAnewSweepsOnlyWhenItEnteredLiveAndIsTall() {
        let tall = Self.layout(Self.tall), small = Self.layout(Self.short)
        let other = Self.shown(Self.layout(Self.short, id: "other"))
        #expect(StreamingReveal.landing(of: tall, expansion: [:], shown: nil, gate: Gate()) == nil)
        #expect(StreamingReveal.landing(of: tall, expansion: [:], shown: other, gate: Gate()) == nil)
        let whole = StreamingReveal.landing(of: tall, expansion: [:], shown: other, gate: Gate(entersLive: true))
        #expect(whole == .init(old: .start, whole: true))
        var reveal = StreamingReveal()
        if let whole { reveal.land(whole, layout: tall, drawn: [:], at: .zero) }
        #expect(reveal.bands.last?.sweep != nil)

        var fades = StreamingReveal()
        if let landing = StreamingReveal.landing(of: small, expansion: [:], shown: nil, gate: Gate(entersLive: true)) {
            fades.land(landing, layout: small, drawn: [:], at: .zero)
        }
        #expect(fades.bands.isEmpty, "a small reply never fades in whole")
    }

    @Test func noBandRedrawsTheWholeCell() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 120)
        #expect(StreamingReveal().dirtyRect(in: bounds) == bounds)
    }

    /// A UIKit layer turns about its centre: the start moves the bottom-trailing corner straight down by the offset.
    @Test func theSpringStartsFromTheBottomTrailingCornerOfACentredLayer() {
        let size = CGSize(width: 400, height: 100)
        let start = CATransform3DGetAffineTransform(PromptSpring.start(size: size, anchorPoint: CGPoint(x: 0.5, y: 0.5), flipped: true))
        // In the anchor's coordinates the bottom-trailing corner is (w/2, h/2), the top-leading (-w/2, -h/2).
        #expect(CGPoint(x: 200, y: 50).applying(start) == CGPoint(x: 200, y: 50 + PromptSpring.offset))
        let leading = CGPoint(x: -200, y: -50).applying(start)
        #expect(abs(leading.x - (200 - 400 * PromptSpring.scale)) < 0.001)
        #expect(abs(leading.y - (50 - 100 * PromptSpring.scale + PromptSpring.offset)) < 0.001)
        // An origin anchor is the bounds form.
        #expect(CATransform3DEqualToTransform(PromptSpring.start(size: size, anchorPoint: .zero, flipped: true),
                                              PromptSpring.start(bounds: CGRect(origin: .zero, size: size), flipped: true)))
    }
}
