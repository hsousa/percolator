#if os(macOS)
import AppKit
import Testing

/// Overlay scrollers whatever pointing device the host has (#1143): legacy ones (no trackpad: CI runners, a mouse-only
/// Mac) take width, so geometry would differ per host. A test wanting legacy sets `scrollerStyle` (the transcript
/// probe's `scrollers:` before its window opens, #1148).
///
/// AppKit caches `NSScroller.preferredScrollerStyle` on its first read, so the pin must land before any test reads it,
/// whatever the order (#1246). Swift Testing builds every suite's traits while discovering tests, before any test runs
/// and whatever the filter: `TestWindowTests` carries this trait, so creating it pins. `TestWindow` pins again (a no-op).
struct OverlayScrollers: SuiteTrait {
    static let pin: Void = {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleShowScrollBars"] = "WhenScrolling"
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }()

    init() { Self.pin }
}

extension Trait where Self == OverlayScrollers {
    /// Pins overlay scrollers at test discovery.
    static var overlayScrollers: Self { Self() }
}

/// THE window hosted tests order in (#883; `TestWindowGuardTests`): placed far off every screen and kept there (no
/// frame constraining), so a run shows nothing on the person's desktop; it can still become key and first responder,
/// lays out and draws. `isReleasedWhenClosed` is false (#882: `close()` on a code-built window released it twice).
@MainActor class TestWindow: NSWindow {
    /// Far beyond any display arrangement's bounds.
    static let offScreenOrigin = NSPoint(x: -30_000, y: -30_000)

    init(size: NSSize, styleMask: NSWindow.StyleMask = [.titled]) {
        OverlayScrollers.pin
        super.init(
            contentRect: NSRect(origin: Self.offScreenOrigin, size: size), styleMask: styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        // No open/close animation (#1532): each one runs on a thread of GCD's user-interactive pool, some never end, and
        // a full run's (thousands) filled the pool, so a layout `layOutNow` started there waited out its whole budget.
        animationBehavior = .none
        setFrameOrigin(Self.offScreenOrigin)
    }

    convenience init(width: CGFloat, height: CGFloat, styleMask: NSWindow.StyleMask = [.titled]) {
        self.init(size: NSSize(width: width, height: height), styleMask: styleMask)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Ordering in never pulls the window back onto a screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// A key no view handled ends here instead of in `NSBeep` (tests send unhandled keys on purpose). NSWindow's own key
    /// handling (Tab key-view loop, menu key equivalents) is off: a test needing it overrides this or uses a plain NSWindow.
    override func keyDown(with event: NSEvent) {}

    /// A command still runs where the chain from the window handles it; one nothing handles ends silently, not in `NSBeep`.
    override func doCommand(by selector: Selector) {
        _ = tryToPerform(selector, with: nil)
    }

    /// Orders the window in, off-screen.
    func show() {
        setFrameOrigin(Self.offScreenOrigin)
        orderFrontRegardless()
    }

    /// Orders the window in off-screen and makes it key (key events, first responder).
    func showKey() {
        setFrameOrigin(Self.offScreenOrigin)
        makeKeyAndOrderFront(nil)
    }

    /// ON the main screen: only for opt-in perf runs (`PERCOLATOR_PERF=1`) measuring what the compositor and a display
    /// refresh do; never in a default run.
    func showOnScreen() {
        setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
        orderFrontRegardless()
    }

    /// ON the main screen (its display link ticks and a Metal layer presents) but invisible to the person: fully
    /// transparent, click-through and behind every other window, so an opt-in benchmark runs while they work.
    func showOnScreenHidden() {
        alphaValue = 0
        ignoresMouseEvents = true
        setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
        orderBack(nil)
    }
}
#endif
