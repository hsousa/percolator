import AppKit
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// #323: what the host tab shows over its surface.
@Suite(.timeLimit(.minutes(1))) struct BrowserHostOverlayTests {
    @Test func aRefusalWinsOverEveryContextState() {
        let failure = ProtocolError(code: .browserUnavailable, message: "no host")
        #expect(BrowserHostOverlayContent.of(failure: failure, contextID: nil, hadContext: false) == .unavailable(failure))
        #expect(BrowserHostOverlayContent.of(failure: failure, contextID: 3, hadContext: true) == .unavailable(failure))
    }

    @Test func noContextYetLoadsAndALostOneIsBlank() {
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: nil, hadContext: false) == .loading)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: nil, hadContext: true) == .blank)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: 3, hadContext: true) == .none)
        #expect(BrowserHostOverlayContent.of(failure: nil, contextID: 3, hadContext: false) == .none)
    }

    /// #1679: the glow around a page an agent drives lets every click through and stands still under Reduce Motion.
    @MainActor @Test func theAgentGlowTakesNoClicksAndRespectsReduceMotion() {
        let glow = BrowserAgentGlowView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        glow.layoutSubtreeIfNeeded()
        for point in [NSPoint(x: 0, y: 0), NSPoint(x: 1, y: 50), NSPoint(x: 100, y: 50)] { #expect(glow.hitTest(point) == nil) }
        glow.update(reduceMotion: false)
        #expect(glow.isPulsing)
        glow.update(reduceMotion: true)
        #expect(!glow.isPulsing)
        glow.viewDidMoveToWindow()
        #expect(!glow.isPulsing)
    }
}
