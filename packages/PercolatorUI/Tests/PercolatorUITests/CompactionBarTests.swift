#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// #910: the compacting card's indeterminate bar. The thumb slides on a Core Animation (never per frame), stands still
/// under Reduce Motion, and re-makes its slide for a new width; the host is decorative.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct CompactionBarTests {
    static let size = CGRect(x: 0, y: 0, width: 200, height: 4)

    @Test func theThumbSlidesUnlessMotionIsReduced() {
        let bar = CompactionBarLayers()
        bar.layout(in: Self.size, scale: 2)
        bar.update(trackColor: CGColor(gray: 0.9, alpha: 1), thumbColor: CGColor(gray: 0.2, alpha: 1), reduceMotion: false)
        #expect(bar.isSliding)
        bar.update(trackColor: CGColor(gray: 0.9, alpha: 1), thumbColor: CGColor(gray: 0.2, alpha: 1), reduceMotion: true)
        #expect(!bar.isSliding)
    }

    @Test func aNewWidthRemakesTheSlideAndNoWidthStandsStill() {
        let bar = CompactionBarLayers()
        bar.update(trackColor: CGColor(gray: 0.9, alpha: 1), thumbColor: CGColor(gray: 0.2, alpha: 1), reduceMotion: false)
        #expect(!bar.isSliding, "nothing to slide across before it has a width")
        bar.layout(in: Self.size, scale: 0)
        #expect(bar.isSliding)
        bar.layout(in: CGRect(x: 0, y: 0, width: 300, height: 4), scale: 2)
        #expect(bar.isSliding)
    }

    @Test func resumeBringsBackAnAnimationTheSystemStripped() {
        let bar = CompactionBarLayers()
        bar.resume()
        #expect(!bar.isSliding, "before the first update there is nothing to resume")
        bar.layout(in: Self.size, scale: 2)
        bar.update(trackColor: CGColor(gray: 0.9, alpha: 1), thumbColor: CGColor(gray: 0.2, alpha: 1), reduceMotion: false)
        bar.layer.sublayers?.first?.removeAllAnimations()
        #expect(!bar.isSliding)
        bar.resume()
        #expect(bar.isSliding)
    }

    @Test func theHostFollowsItsFrameAppearanceAndMotionAndIsDecorative() {
        let view = CompactionBarNSView(frame: NSRect(x: 0, y: 0, width: 120, height: 4))
        view.layout()
        #expect(view.isSliding)
        view.update(reduceMotion: true)
        #expect(!view.isSliding)
        view.viewDidChangeEffectiveAppearance()
        #expect(!view.isSliding, "an appearance change keeps the motion setting")
        view.update(reduceMotion: false)
        view.setFrameSize(NSSize(width: 240, height: 4))
        #expect(view.isSliding)
        #expect(view.hitTest(NSPoint(x: 5, y: 2)) == nil)
    }

    /// The SwiftUI twin (`TurnActivityRow`, the iOS card and the macOS fallback): hosted in a window it draws the card's
    /// bar as the representable's view, sliding, and the row stays one element reading the title.
    @Test func theHostedCardPutsTheSlidingBarInAWindow() throws {
        let row = TurnActivityRow(activity: TurnActivity(status: .compacting, startedAt: Date(timeIntervalSince1970: 0)))
        let host = NSHostingView(rootView: row.frame(width: 320).environment(\._accessibilityReduceMotion, false))
        let window = TestWindow(width: 320, height: 160)
        window.contentView = host
        window.show()
        host.layoutSubtreeIfNeeded()
        func bars(in view: NSView) -> [CompactionBarNSView] {
            (view as? CompactionBarNSView).map { [$0] } ?? view.subviews.flatMap(bars)
        }
        let found = bars(in: host)
        #expect(found.count == 1)
        #expect(found.first?.isSliding == true)
        window.close()
    }

    /// The SwiftUI twin of the job line (#1100): under the call, wrapping at a narrow width (the iPhone column), never
    /// cut; the call's row grows only by the line.
    @Test func theHostedCallAddsTheWrappingJobLine() {
        func height(_ job: ToolJob?, width: Double) -> Double {
            let tool = ToolJobLayoutTests.bash(job: job)
            return NSHostingView(rootView: ToolLine(tool: tool).frame(width: width).fixedSize(horizontal: false, vertical: true))
                .fittingSize.height
        }
        let plain = height(nil, width: 320)
        let running = height(ToolJobLayoutTests.running, width: 320)
        #expect(running > plain)
        let waiting = height(ToolJobLayoutTests.waiting, width: 320)
        #expect(waiting > running)
        #expect(height(ToolJobLayoutTests.waiting, width: 1400) < waiting)
    }

    /// The SwiftUI activity line (#1100: words, spinner and the turn's time, no chip): the time follows the words.
    @Test func theHostedActivityLineShowsTheTurnsTime() {
        func width(_ startedAt: Date?) -> Double {
            let row = TurnActivityRow(activity: TurnActivity(status: .thinking, startedAt: startedAt))
            return NSHostingView(rootView: row.fixedSize()).fittingSize.width
        }
        #expect(width(Date(timeIntervalSinceNow: -75)) > width(nil))
    }
}
#endif
