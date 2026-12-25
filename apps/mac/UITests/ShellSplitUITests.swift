import XCTest

/// The window's own sidebar split (#1560).
final class ShellSplitUITests: PercolatorUITestCase {
    private func openWindow() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
    }

    private func waitForWorkspace(
        minX expected: CGFloat, accuracy: CGFloat = 2, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let workspace = element("workspace")
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in abs(workspace.frame.minX - expected) <= accuracy }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [settled], timeout: 10), .completed,
                       "\(message): workspace at \(workspace.frame.minX), not \(expected)", file: file, line: line)
    }

    private func drag(_ element: XCUIElement, by dx: CGFloat) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.click(forDuration: 0.2, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)))
    }

    /// The toolbar button, View ▸ Show/Hide Sidebar and ⌃⌘S are one switch; hidden, the regions reach the window's edge.
    func testTheSidebarHidesAndShows() async throws {
        try await openWindow()
        let window = app.windows.firstMatch.frame
        let shown = element("workspace").frame.minX
        XCTAssertGreaterThan(shown - window.minX, 240)

        XCTAssertEqual(element("sidebar-toggle").label, "Hide Sidebar")
        element("sidebar-toggle").click()
        waitForWorkspace(minX: window.minX, "the button hid nothing")
        XCTAssertEqual(element("sidebar-toggle").label, "Show Sidebar")
        XCTAssertFalse(element("session-row-feature").exists && element("session-row-feature").isHittable, "a hidden sidebar's row takes clicks")
        XCTAssertFalse(element("sidebar-add-menu").exists, "the sidebar's menus stayed in the toolbar")

        app.menuBars.menuBarItems["View"].click()
        XCTAssertTrue(app.menuItems["Show Sidebar"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.menuItems.matching(NSPredicate(format: "title ENDSWITH 'Sidebar'")).count, 1, "the system's own item is there too")
        XCTAssertTrue(app.menuItems["Enter Full Screen"].exists, "View lost Enter Full Screen")
        app.menuItems["Show Sidebar"].firstMatch.click()
        waitForWorkspace(minX: shown, "the menu showed nothing")
        XCTAssertTrue(rootRow().isHittable)
        rootRow().click()
        waitForWindowTitle("demo")

        app.typeKey("s", modifierFlags: [.control, .command])
        waitForWorkspace(minX: window.minX, "⌃⌘S hid nothing")
    }

    /// Hiding the sidebar disables what is in it, never a sheet it presents (#1580).
    func testASheetOfTheHiddenSidebarStaysUsable() async throws {
        try await openWindow()
        element("sidebar-add-menu").click()
        app.menuItems["Group"].firstMatch.click()
        let field = element("group-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no New Group sheet")
        app.typeKey("s", modifierFlags: [.control, .command])
        waitForWorkspace(minX: app.windows.firstMatch.frame.minX, "⌃⌘S hid nothing")
        XCTAssertTrue(field.isEnabled, "the sheet went dead with the sidebar")
        element("group-name-cancel").click()
        waitUntilGone("group-name-field")
    }

    /// The toolbar's menus open from anywhere on their glass, the gap before the chevron and the rim included.
    func testTheToolbarsMenusOpenFromAnywhereOnThem() async throws {
        try await openWindow()
        for (menu, item) in [("sidebar-add-menu", app.menuItems["Group"]), ("sidebar-sort-menu", app.menuItems["Alphabetical"])] {
            for x in [0.12, 0.5, 0.88] {
                element(menu).coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).click()
                XCTAssertTrue(item.firstMatch.waitForExistence(timeout: 5), "\(menu) doesn't open at \(x)")
                app.typeKey(.escape, modifierFlags: [])
                XCTAssertTrue(item.firstMatch.waitForNonExistence(timeout: 5))
            }
        }
    }

    /// The divider resizes within bounds, goes back to the standard width on a double-click, and hides far below the least.
    func testTheDividerResizesAndHides() async throws {
        try await openWindow()
        let window = app.windows.firstMatch.frame
        let shown = element("workspace").frame.minX
        drag(element("sidebar-divider"), by: 80)
        waitForWorkspace(minX: shown + 80, accuracy: 5, "the drag resized nothing")
        element("sidebar-divider").doubleClick()
        waitForWorkspace(minX: shown, "a double-click didn't restore the width")
        drag(element("sidebar-divider"), by: -60)
        waitForWorkspace(minX: shown - 10, "the least width wasn't kept")
        drag(element("sidebar-divider"), by: -200)
        waitForWorkspace(minX: window.minX, "a drag to the edge didn't hide the sidebar")
    }

    /// A wide sidebar gives way in a narrow window, which itself stops before the workspace gets too little.
    func testANarrowWindowKeepsRoomForTheWorkspace() async throws {
        try await openWindow()
        drag(element("sidebar-divider"), by: 200)
        let window = app.windows.firstMatch
        waitForWorkspace(minX: window.frame.minX + 400, accuracy: 3, "the sidebar isn't at its widest")
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -1, dy: 0))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -window.frame.width + 200, dy: 0)))
        XCTAssertEqual(window.frame.width, 570, accuracy: 60, "the window's least width")
        XCTAssertGreaterThanOrEqual(window.frame.maxX - element("workspace").frame.minX, 318, "the workspace was crushed")
        XCTAssertTrue(element("sidebar-toggle").isHittable)
    }

    /// The host's name is on the tab titles' line (#1580), the list under it, and the sidebar's buttons end where the
    /// regions start.
    func testTheHostRowAlignsWithTheRegions() async throws {
        try await openWindow()
        assertAligned(element("host-button"))
        XCTAssertGreaterThanOrEqual(projectHeader().frame.minY, element("host-button").frame.maxY, "the list runs under the host row")
    }

    private func assertAligned(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-agent'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5) && tab.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(row.frame.midY, tab.frame.midY, accuracy: 2, "the host row is off the tab titles' line", file: file, line: line)
        let toggle = element("sidebar-toggle").frame
        XCTAssertEqual(element("workspace").frame.minX - toggle.maxX, 8, accuracy: 3, "the toolbar's title is off the regions' edge", file: file, line: line)
    }
}
