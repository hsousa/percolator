import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptBottomPaddingTests {
    @Test func aCollapseThatShortensTheDocumentPadsTheShortfall() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        #expect(padding.height == 120)
        #expect(padding.isActive)
    }

    @Test func aCollapseThatStillFillsTheViewportPadsNothing() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 300, realMax: 380)
        #expect(!padding.isActive)
    }

    @Test func scrollingUpShrinksItAndItNeverComesBack() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        do { let changed = padding.observe(offset: 440, realMax: 380); #expect(changed) }
        #expect(padding.height == 60)
        // Scrolling back down does not restore it.
        do { let changed = padding.observe(offset: 500, realMax: 380); #expect(!changed) }
        #expect(padding.height == 60)
        do { let changed = padding.observe(offset: 370, realMax: 380); #expect(changed) }
        #expect(!padding.isActive)
        do { let changed = padding.observe(offset: 500, realMax: 380); #expect(!changed) }
        #expect(!padding.isActive)
    }

    @Test func contentLandingBelowConsumesIt() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        do { let changed = padding.observe(offset: 500, realMax: 450); #expect(changed) }
        #expect(padding.height == 50)
    }

    @Test func aSecondCollapseNeverShrinksWhatTheFirstNeeds() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        padding.grant(offset: 500, realMax: 450)
        #expect(padding.height == 120)
    }

    @Test func aNewCollapseAfterItWentGrantsAgain() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        padding.observe(offset: 300, realMax: 380)
        #expect(!padding.isActive)
        padding.grant(offset: 300, realMax: 250)
        #expect(padding.height == 50)
    }

    @Test func clearDropsIt() {
        var padding = TranscriptBottomPadding()
        padding.grant(offset: 500, realMax: 380)
        padding.clear()
        #expect(!padding.isActive)
    }
}
