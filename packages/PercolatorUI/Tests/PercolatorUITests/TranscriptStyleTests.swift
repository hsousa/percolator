import CoreGraphics
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptStyleTests {
    /// The base tokens the epic settled (#1025): one slot, one card radius, one hairline, one band.
    @Test func baseTokenValues() {
        #expect(BaseTokens.markSlot == 20)
        #expect(BaseTokens.cardCornerRadius == 12)
        #expect(BaseTokens.hairlineOpacity == 0.1)
        #expect(BaseTokens.bandOpacity == 0.04)
        #expect(BaseTokens.tintedFillOpacity == 0.14)
    }

    @Test func macAndTouchDifferOnlyInGlyphDesignSizeAndHitTargets() {
        let (mac, touch) = (TranscriptStyle.mac, TranscriptStyle.touch)
        #expect(mac.line.markSlot == 20)
        #expect(mac.line.glyphSize == 15)
        #expect(touch.line.glyphSize == 17)
        #expect(mac.line.gap == 8)
        #expect(mac.requestCard.minHitTarget == 0)
        #expect(touch.requestCard.minHitTarget == 44)
        // Everything else is one geometry.
        var aligned = touch
        aligned.line.glyphSize = mac.line.glyphSize
        aligned.requestCard.minHitTarget = mac.requestCard.minHitTarget
        aligned.designBodySize = mac.designBodySize
        #expect(aligned == mac)
    }

    @Test(arguments: [TranscriptStyle.mac, .touch]) func archetypesReadTheBase(style: TranscriptStyle) {
        #expect(style.line.markSlot == BaseTokens.markSlot)
        #expect(style.card.cornerRadius == BaseTokens.cardCornerRadius)
        #expect(style.card.hairlineOpacity == BaseTokens.hairlineOpacity)
        #expect(style.card.bandOpacity == BaseTokens.bandOpacity)
        #expect(style.requestCard.card == style.card)
        #expect(style.requestCard.tint == .attention)
        #expect(style.requestCard.tintOpacity == BaseTokens.tintedFillOpacity)
        #expect(style.contentBlock.cornerRadius == BaseTokens.cardCornerRadius)
        #expect(style.contentBlock.hairlineOpacity == BaseTokens.hairlineOpacity)
        // #1442: the old pending-card values live here now.
        #expect(style.requestCard.hoverOpacity == 0.03)
        #expect(style.requestCard.buttonFillOpacity == 0.07)
    }

    /// #1442: a request card's band carries the needs-you tint only while it waits; answered, the plain card band.
    @Test(arguments: [TranscriptStyle.mac, .touch]) func theNeedsYouBandOnlyWhilePending(style: TranscriptStyle) {
        #expect(style.requestCard.band(pending: true) == .needsYou(.attention, opacity: BaseTokens.tintedFillOpacity))
        #expect(style.requestCard.band(pending: false) == .plain(opacity: style.card.bandOpacity))
    }

    @Test func scalesSizesWithTheTextButNotRadiiOpacitiesOrHitTargets() {
        let (touch, style) = (TranscriptStyle.touch, TranscriptStyle.touch.scaled(bodySize: 34))   // twice the design size
        let (padding, pill): (CGFloat, CGFloat) = (touch.card.padding * 2, touch.requestCard.pillHorizontalPadding * 2)
        #expect(style.line.markSlot == 40)
        #expect(style.line.glyphSize == 34)
        #expect(style.line.gap == 16)
        #expect(style.card.padding == padding)
        #expect(style.requestCard.card.padding == style.card.padding)
        #expect(style.requestCard.pillHorizontalPadding == pill)
        #expect(style.card.cornerRadius == BaseTokens.cardCornerRadius)
        #expect(style.contentBlock.cornerRadius == BaseTokens.cardCornerRadius)
        #expect(style.card.hairlineOpacity == BaseTokens.hairlineOpacity)
        #expect(style.requestCard.minHitTarget == 44)
    }

    @Test func atTheDesignSizeOrWithoutOneTheStyleIsUnchanged() {
        #expect(TranscriptStyle.mac.scaled(bodySize: 15) == .mac)
        #expect(TranscriptStyle.touch.scaled(bodySize: 17) == .touch)
        #expect(TranscriptStyle.mac.scaled(bodySize: 0) == .mac)
        #expect(TranscriptStyle.mac.scaled(bodySize: 30).scaled(bodySize: 15) == .mac)
    }

    @Test func theContextScalesItsStyleToItsBodySize() {
        let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptStyle.current.designBodySize * 1.5,
                                              linkingFiles: false)
        #expect(context.style == .current)
        let glyph: CGFloat = TranscriptStyle.current.line.glyphSize * 1.5
        #expect(context.rowStyle.line.glyphSize == glyph)
    }

    /// The style is part of the layout cache key (ADR 0014): another style is another slot, laid out again.
    @Test func aStyleChangeMissesTheLayoutCache() {
        let base = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        var restyled = base
        restyled.style.card.padding += 1
        #expect(base != restyled)
        #expect(base.hashValue != restyled.hashValue)

        let row = TranscriptRow.text(id: "a", text: "Hello", isStreaming: false)
        let pieces = TranscriptPieceCache()
        _ = TranscriptLayoutBuilder.layout(row, version: 1, context: base, pieces: pieces)
        let built = pieces.builds
        _ = TranscriptLayoutBuilder.layout(row, version: 1, context: base, pieces: pieces)
        #expect(pieces.builds == built)
        _ = TranscriptLayoutBuilder.layout(row, version: 1, context: restyled, pieces: pieces)
        #expect(pieces.builds > built)
    }
}
