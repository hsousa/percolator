import XCTest

/// The Settings window's own size (#309): it opens at the ideal size every time (never a saved or dragged frame) and
/// the user can resize it while it is open.
final class SettingsWindowUITests: PercolatorUITestCase {
    private var settingsWindow: XCUIElement { app.windows["com_apple_SwiftUI_Settings_window"] }

    /// Drags `window`'s bottom-right corner by (-80, -40): in, so the 1024x768 VM screen never clips it.
    private func dragCornerIn(_ window: XCUIElement) {
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.3, thenDragTo: corner.withOffset(CGVector(dx: -80, dy: -40)))
    }

    func testSettingsWindowOpensAtItsIdealSizeEveryTimeAndResizes() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        // A frame AppKit saved earlier (the 900x492 the scene used to pin) must not be restored.
        launchApp(extraArguments: ["-NSWindow Frame com_apple_SwiftUI_Settings_window", "62 124 900 492 0 0 1024 768 "])
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))

        // Control: the same corner drag on the (resizable) main window, proving the gesture resizes a window.
        let main = app.windows.element(boundBy: 0)
        let mainBefore = main.frame
        dragCornerIn(main)
        XCTAssertLessThan(main.frame.width, mainBefore.width - 40, "the control drag didn't resize the main window")

        openSettings(tab: "Hosts", pane: "hosts-pane")
        let window = settingsWindow
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let opened = window.frame
        // `SettingsWindowSizing.idealSize` 660 wide.
        XCTAssertLessThanOrEqual(opened.width, 700, "the Settings window opened at \(opened.width) pt wide")

        dragCornerIn(window)
        let resized = window.frame
        XCTAssertLessThan(resized.width, opened.width - 40, "the Settings window didn't resize (\(opened) -> \(resized))")

        // Closed and reopened, it is back at the ideal size: Settings never remembers a size.
        window.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForNonExistence(timeout: 10), "the Settings window didn't close")
        openSettings(tab: "Hosts", pane: "hosts-pane")
        XCTAssertTrue(settingsWindow.waitForExistence(timeout: 10))
        let reopened = settingsWindow.frame
        XCTAssertEqual(reopened.width, opened.width, accuracy: 1, "reopened at \(reopened), first opened at \(opened)")
        XCTAssertEqual(reopened.height, opened.height, accuracy: 1, "reopened at \(reopened), first opened at \(opened)")
    }
}
