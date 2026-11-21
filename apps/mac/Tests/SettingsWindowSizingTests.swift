import AppKit
@testable import Percolator_Dev
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SettingsWindowSizingTests {
    private func fixedWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 492), styleMask: [.titled, .closable],
            backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 900, height: 492)
        window.contentMaxSize = CGSize(width: 900, height: 492)
        window.setFrameAutosaveName("SettingsWindowSizingTests-\(UUID().uuidString)")
        return window
    }

    private func contentSize(_ window: NSWindow) -> CGSize { window.contentRect(forFrameRect: window.frame).size }

    @Test func aResetMakesTheWindowResizableAtTheIdealSizeWithoutAutosave() {
        let window = fixedWindow()
        SettingsWindowSizing.configure(window, resetSize: true)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.contentMinSize == SettingsWindowSizing.minSize)
        #expect(window.contentMaxSize == SettingsWindowSizing.maxSize)
        #expect(window.frameAutosaveName.isEmpty)
        #expect(contentSize(window) == SettingsWindowSizing.idealSize)
    }

    @Test func anUpdateRestoresResizabilityButKeepsTheDraggedSize() {
        let window = fixedWindow()
        SettingsWindowSizing.configure(window, resetSize: true)
        window.setContentSize(CGSize(width: 800, height: 600))
        // SwiftUI re-applies its fixed sizing and autosave after ours; the next update undoes that without resizing.
        window.styleMask.remove(.resizable)
        window.contentMaxSize = CGSize(width: 800, height: 600)
        window.setFrameAutosaveName("SettingsWindowSizingTests-again-\(UUID().uuidString)")
        SettingsWindowSizing.configure(window, resetSize: false)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.contentMaxSize == SettingsWindowSizing.maxSize)
        #expect(window.frameAutosaveName.isEmpty)
        #expect(contentSize(window) == CGSize(width: 800, height: 600))
    }

    @Test func theSizeResetsOnceVisibleAndAgainAfterEachClose() {
        var openSize = SettingsWindowSizing.OpenSize()
        let hidden = openSize.takeReset(windowVisible: false)
        #expect(!hidden, "not before the window shows: AppKit sizes it after")
        let shown = openSize.takeReset(windowVisible: true)
        #expect(shown)
        let whileOpen = openSize.takeReset(windowVisible: true)
        #expect(!whileOpen, "a dragged size lasts while the window is open")
        openSize.windowClosed()
        let closedHidden = openSize.takeReset(windowVisible: false)
        #expect(!closedHidden)
        let reopened = openSize.takeReset(windowVisible: true)
        #expect(reopened, "a reopened window starts at the ideal size again")
    }
}
