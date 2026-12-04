#if os(macOS)
import AppKit
import Testing

/// Overlay scrollers are pinned before AppKit's first read, whatever the test order (#1246). This suite never makes a
/// `TestWindow` and carries no pin of its own: run alone, only the discovery-time pin (`OverlayScrollers`) is in place.
@MainActor @Suite(.timeLimit(.minutes(1))) struct OverlayScrollersTests {
    @Test func aScrollViewMadeBeforeAnyTestWindowGetsOverlayScrollers() {
        // The argument domain, not the merged value: the host's global default may say the same.
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        #expect(arguments["AppleShowScrollBars"] as? String == "WhenScrolling")
        #expect(NSScroller.preferredScrollerStyle == .overlay)
        #expect(NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100)).scrollerStyle == .overlay)
    }
}
#endif
