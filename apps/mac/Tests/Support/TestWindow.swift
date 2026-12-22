import AppKit

/// THE window hosted tests order in (#883; `TestWindowGuardTests`): placed far off every screen and kept there (no
/// frame constraining), so a run shows nothing on the person's desktop; it can still become key and first responder,
/// lays out and draws. `isReleasedWhenClosed` is false (#882: `close()` on a code-built window released it twice).
/// PercolatorUI tests have the same helper.
@MainActor class TestWindow: NSWindow {
    /// Far beyond any display arrangement's bounds.
    static let offScreenOrigin = NSPoint(x: -30_000, y: -30_000)

    init(size: NSSize, styleMask: NSWindow.StyleMask = [.titled]) {
        super.init(
            contentRect: NSRect(origin: Self.offScreenOrigin, size: size), styleMask: styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        // No open/close animation (#1532): each takes a thread of GCD's user-interactive pool, some for good.
        animationBehavior = .none
        setFrameOrigin(Self.offScreenOrigin)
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
}
