import AppKit
import SwiftUI

/// Sizes the Settings window. SwiftUI's `Settings` scene with a `NavigationSplitView` keeps its window at a fixed
/// 900x492 whatever the content's frame, column widths or `windowResizability` say, and re-applies that after any
/// change (VM-measured, #309); AppKit also saves and restores its frame (`NSWindow Frame
/// com_apple_SwiftUI_Settings_window`). So the window itself is configured: `.resizable`, `minSize` minimum, no frame
/// autosave, and `idealSize` every time it opens (a size dragged to lasts until the window closes).
struct SettingsWindowSizing: NSViewRepresentable {
    static let minSize = CGSize(width: 560, height: 460)
    static let idealSize = CGSize(width: 660, height: 560)
    static let maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ nsView: AnchorView, context: Context) { nsView.update() }

    /// Applies the sizing to `window`, writing only what differs (it runs on every window update); `resetSize` also
    /// sets its content size to `idealSize`.
    @MainActor
    static func configure(_ window: NSWindow, resetSize: Bool) {
        if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
        if window.contentMinSize != minSize { window.contentMinSize = minSize }
        if window.contentMaxSize != maxSize { window.contentMaxSize = maxSize }
        // The Settings scene's `.preference` style centers the title over a second row for toolbar items: a pushed page's
        // back button then sits under its title. Unified = the back button beside the title, as in any split view.
        if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
        if !window.frameAutosaveName.isEmpty { window.setFrameAutosaveName("") }
        if resetSize { window.setContentSize(idealSize) }
    }

    /// When the window opens at `idealSize`: once it is visible (after AppKit/SwiftUI applied their own frame), and
    /// again after every close (SwiftUI reuses the window).
    struct OpenSize: Equatable {
        private(set) var pending = true

        /// Whether this update should reset the size; consumes the pending reset.
        mutating func takeReset(windowVisible: Bool) -> Bool {
            guard pending, windowVisible else { return false }
            pending = false
            return true
        }

        mutating func windowClosed() { pending = true }
    }

    /// Zero-size, hit-test transparent, hidden from accessibility: never stands in for the content's AX hit test.
    final class AnchorView: NSView {
        private var openSize = OpenSize()
        /// `didUpdate` (SwiftUI re-applies its fixed sizing after ours) and `willClose` of our window.
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            update()
            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.openSize.windowClosed() }
            })
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func isAccessibilityElement() -> Bool { false }

        func update() {
            guard let window else { return }
            SettingsWindowSizing.configure(window, resetSize: openSize.takeReset(windowVisible: window.isVisible))
        }
    }
}
