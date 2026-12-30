import Testing
import UIKit
@testable import PercolatorCompanion

/// #1681: the glow around a page an agent drives lets every touch through and stands still under Reduce Motion.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserAgentGlowTests {
    @Test func itTakesNoTouchesAndRespectsReduceMotion() {
        let glow = BrowserAgentGlowUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        glow.layoutIfNeeded()
        for point in [CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 50), CGPoint(x: 100, y: 50)] {
            #expect(glow.hitTest(point, with: nil) == nil)
        }
        glow.update(reduceMotion: false)
        #expect(glow.isPulsing)
        glow.update(reduceMotion: true)
        #expect(!glow.isPulsing)
        glow.didMoveToWindow()
        #expect(!glow.isPulsing)
    }
}
