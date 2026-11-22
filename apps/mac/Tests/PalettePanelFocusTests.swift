import AppKit
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #914: the palette survives switching apps (the panel loses key with the app), but a click elsewhere in the app closes it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PalettePanelFocusTests {
    @MainActor private final class Shown {
        let parent = TestWindow(size: NSSize(width: 800, height: 600))
        let controller: PalettePanelController
        var closed = false

        init() {
            let context = PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")])
            controller = PalettePanelController(parent: parent, model: PaletteModel(plugins: [], context: context))
            parent.showKey()
            controller.onClosed = { [self] in closed = true }
            controller.show()
        }

        func tearDown() { controller.model.close(); parent.close() }

        func post(_ name: Notification.Name, _ object: AnyObject?) {
            NotificationCenter.default.post(name: name, object: object)
        }
    }

    @Test func switchingAwayFromTheAppKeepsThePaletteOpen() {
        let shown = Shown()
        defer { shown.tearDown() }
        shown.post(NSApplication.willResignActiveNotification, NSApp)
        shown.post(NSWindow.didResignKeyNotification, shown.controller.panel)
        #expect(!shown.closed)
    }

    @Test func losingKeyWithinTheAppClosesThePalette() {
        let shown = Shown()
        defer { shown.tearDown() }
        shown.post(NSWindow.didResignKeyNotification, shown.controller.panel)
        #expect(shown.closed)
    }

    @Test func aKeyLossAfterComingBackClosesThePalette() {
        let shown = Shown()
        defer { shown.tearDown() }
        shown.post(NSApplication.willResignActiveNotification, NSApp)
        shown.post(NSApplication.didBecomeActiveNotification, NSApp)
        shown.post(NSWindow.didResignKeyNotification, shown.controller.panel)
        #expect(shown.closed)
    }
}
