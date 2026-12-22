#if os(macOS)
import AppKit
import Testing

/// Hosted test windows never show on the person's desktop (#883).
@MainActor @Suite(.timeLimit(.minutes(1)), .overlayScrollers) struct TestWindowTests {
    private static func onAnyScreen(_ window: NSWindow) -> Bool {
        NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }

    @Test func anOrderedInWindowStaysOffEveryScreen() {
        let window = TestWindow(width: 400, height: 300)
        defer { window.close() }
        window.show()
        #expect(window.isVisible)
        #expect(!Self.onAnyScreen(window))
        #expect(window.frame.origin == TestWindow.offScreenOrigin)
    }

    /// #1532: ordering in or closing starts no window animation (each takes a GCD thread, some for good).
    @Test func itNeverAnimatesOpeningOrClosing() {
        let window = TestWindow(width: 400, height: 300)
        defer { window.close() }
        #expect(window.animationBehavior == .none)
    }

    @Test func aKeyWindowStaysOffEveryScreenAndTakesFirstResponder() {
        let window = TestWindow(width: 400, height: 300)
        defer { window.close() }
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(field)
        window.showKey()
        #expect(window.makeFirstResponder(field))
        #expect(window.firstResponder === field)
        #expect(!Self.onAnyScreen(window))
    }

    /// Whatever the host's pointing device (#1143): a scroll view in it gets overlay scrollers.
    @Test func aWindowPinsOverlayScrollers() {
        let window = TestWindow(width: 400, height: 300)
        defer { window.close() }
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(scrollView)
        #expect(NSScroller.preferredScrollerStyle == .overlay)
        #expect(scrollView.scrollerStyle == .overlay)
    }

    @Test func resizingKeepsItOffScreen() {
        let window = TestWindow(width: 400, height: 300)
        defer { window.close() }
        window.show()
        window.setContentSize(NSSize(width: 1200, height: 900))
        #expect(!Self.onAnyScreen(window))
    }

    /// Records a command the responder chain from the window reaches.
    private final class Handler: NSResponder {
        var runs = 0
        @objc func testWindowCommand(_ sender: Any?) { runs += 1 }
    }

    /// An unhandled command or key ends in the window (no `NSBeep`), a handled one still runs.
    @Test func theWindowEndsUnhandledCommandsAndKeysButRunsHandledOnes() throws {
        let window = TestWindow(width: 100, height: 100)
        defer { window.close() }
        window.doCommand(by: #selector(Handler.testWindowCommand(_:)))
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.keyDown(with: key)
        let handler = Handler()
        window.nextResponder = handler
        window.doCommand(by: #selector(Handler.testWindowCommand(_:)))
        #expect(handler.runs == 1)
    }

    @Test func closingDoesNotReleaseIt() {
        let window = TestWindow(width: 100, height: 100)
        #expect(!window.isReleasedWhenClosed)
        window.show()
        window.close()
        #expect(!window.isVisible)
    }
}
#endif
