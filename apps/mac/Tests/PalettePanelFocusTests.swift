import AppKit
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #914: only a click outside the palette dismisses it (and Esc, ⌘K); losing key status never does.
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

    @Test func losingKeyKeepsThePaletteOpen() {
        let shown = Shown()
        defer { shown.tearDown() }
        shown.post(NSWindow.didResignKeyNotification, shown.controller.panel)
        #expect(!shown.closed)
    }

    @Test func theParentBecomingKeyHandsKeyBackToThePalette() {
        let shown = Shown()
        defer { shown.tearDown() }
        shown.parent.makeKey()
        #expect(shown.controller.panel.isKeyWindow || !NSApp.isActive)
        #expect(!shown.closed)
    }

    @Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown])
    func aClickInTheParentClosesThePalette(type: NSEvent.EventType) throws {
        let shown = Shown()
        defer { shown.tearDown() }
        let click = try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
            windowNumber: shown.parent.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        NSApp.sendEvent(click)
        #expect(shown.closed)
    }

    @Test func clicksOutsideAreTheParentsAndOtherMainWindowsOnly() {
        let shown = Shown()
        let other = TestWindow(size: NSSize(width: 200, height: 200))
        let menu = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let child = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        menu.isReleasedWhenClosed = false
        child.isReleasedWhenClosed = false
        shown.controller.panel.addChildWindow(child, ordered: .above)
        defer {
            shown.controller.panel.removeChildWindow(child)
            shown.tearDown()
            other.close()
        }
        #expect(shown.controller.isOutside(shown.parent))
        #expect(shown.controller.isOutside(other))
        #expect(!shown.controller.isOutside(shown.controller.panel))
        #expect(!shown.controller.isOutside(child), "the action menu and popovers hang off the panel")
        #expect(!shown.controller.isOutside(menu), "menus and auxiliary panels")
        #expect(!shown.controller.isOutside(nil))
    }
}
