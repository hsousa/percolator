import XCTest

/// The ⌘K palette shell (#863) with the `-UITesting` stub plugin (`UITestPalettePlugin`): opens and closes, keyboard-only
/// navigation, ↵ / ⌘↵, a pushed list with its breadcrumb, ⇥ scopes, the ⌘K action list, a click outside; and the
/// real Commands section after it.
final class CommandPaletteUITests: PercolatorUITestCase {
    private func launchAndOpen() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        openPalette()
    }

    private func openPalette() {
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-field").waitForExistence(timeout: 5), "⌘K opened no palette")
    }

    /// The alert a stub action raised, then dismissed.
    private func expectRan(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts["Palette ran \(what)"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "\(what) didn't run", file: file, line: line)
        app.buttons["OK"].firstMatch.click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: text)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "the alert stayed", file: file, line: line)
    }

    func testCommandKOpensWithTheEmptyStateAndEscapeCloses() async throws {
        try await launchAndOpen()
        XCTAssertTrue(element("palette-row-ui-test-hello").waitForExistence(timeout: 5), "no empty state")
        XCTAssertFalse(element("palette-row-ui-test-color-red").exists, "colors aren't in the empty state")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-field")
        openPalette()
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-action-run").waitForExistence(timeout: 5), "⌘K inside lists the row's actions")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-action-run")
        XCTAssertTrue(element("palette-field").exists, "Esc closed the action list, not the palette")
    }

    /// ⌘K floats the actions as a child menu over the palette (#904): the list stays behind it, its own field filters,
    /// ↵ runs, Esc closes it back to the list with the selection kept.
    func testTheActionMenuFloatsOverTheListFiltersRunsAndEscapeCloses() async throws {
        try await launchAndOpen()
        app.typeText("say")
        XCTAssertTrue(element("palette-row-ui-test-hello").waitForExistence(timeout: 5))
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-action-menu").waitForExistence(timeout: 5), "⌘K showed no action menu")
        XCTAssertTrue(element("palette-row-ui-test-hello").exists, "the list hides behind the menu")
        XCTAssertEqual(element("palette-action-menu-title").label, "Say Hello")
        XCTAssertTrue(element("palette-action-run").exists && element("palette-action-goodbye").exists)

        app.typeText("good")
        waitUntilGone("palette-action-run")
        XCTAssertTrue(element("palette-action-goodbye").exists, "the menu's field filters the actions")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-action-menu")
        XCTAssertTrue(element("palette-row-ui-test-hello").exists, "Esc returns to the list")
        XCTAssertEqual(element("palette-field").value as? String, "say", "the filter didn't leak into the palette's field")

        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-action-goodbye").waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        expectRan("Hello")
    }

    func testReturnAndCommandReturnRunTheSelectedRow() async throws {
        try await launchAndOpen()
        app.typeText("say")
        XCTAssertTrue(element("palette-row-ui-test-hello").waitForExistence(timeout: 5))
        XCTAssertTrue(element("palette-footer-secondary").exists, "the footer shows ⌘↵")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        expectRan("Hello")

        openPalette()
        app.typeText("say")
        XCTAssertTrue(element("palette-row-ui-test-hello").waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: .command)
        expectRan("Goodbye")
    }

    func testAPushedListHasABreadcrumbAndBackspaceGoesBack() async throws {
        try await launchAndOpen()
        app.typeText("pick")
        XCTAssertTrue(element("palette-row-ui-test-pick").waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("palette-breadcrumb").waitForExistence(timeout: 5), "no breadcrumb")
        XCTAssertTrue(element("palette-row-ui-test-color-blue").waitForExistence(timeout: 5))
        app.typeKey(.delete, modifierFlags: [])
        waitUntilGone("palette-breadcrumb")
        XCTAssertEqual(element("palette-field").value as? String, "pick", "going back restores the query")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("palette-row-ui-test-color-blue").waitForExistence(timeout: 5))
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        expectRan("Blue")
    }

    func testTabNarrowsToTheRowsScope() async throws {
        try await launchAndOpen()
        app.typeText("re")
        XCTAssertTrue(element("palette-row-ui-test-color-red").waitForExistence(timeout: 5))
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(element("palette-breadcrumb").waitForExistence(timeout: 5), "⇥ didn't narrow")
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(element("palette-row-ui-test-color-blue").waitForExistence(timeout: 5), "the scope lists its rows")
        XCTAssertFalse(element("palette-row-ui-test-hello").exists, "other sections are out of the scope")
        app.typeKey(.delete, modifierFlags: [])
        waitUntilGone("palette-breadcrumb")
    }

    /// The registry's commands (#864): a row shows the shortcut its menu item has, and ↵ runs it.
    func testACommandRowShowsItsShortcutAndRuns() async throws {
        try await launchAndOpen()
        app.typeText("add host")
        let row = element("palette-row-command:add-host")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Add Host command")
        XCTAssertEqual(row.label, "Add Host…")
        XCTAssertEqual(row.value as? String, "⇧⌘H", "the row shows its menu shortcut")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        XCTAssertTrue(element("add-host-mode").waitForExistence(timeout: 10), "Add Host didn't run")
    }

    func testAClickOutsideCloses() async throws {
        try await launchAndOpen()
        element("session-row-feature").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        waitUntilGone("palette-field")
    }
}
