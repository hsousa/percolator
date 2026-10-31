import XCTest

final class FocusUITests: PercolatorUITestCase {
    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    private func waitForFocus(_ element: XCUIElement, _ expected: Bool, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "hasKeyboardFocus == %@", NSNumber(value: expected))
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Opens session `a` with a visible terminal, then returns after the terminal printed its prompt. `a` and `b` are
    /// worktree sessions (rows of their own; the project's home is its header).
    private func openSessionWithTerminal() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "a", "b"])
        launchApp()
        XCTAssertTrue(element("session-row-a").waitForExistence(timeout: 20))
        element("session-row-a").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
    }

    func testTheComposerKeepsFocusAcrossSessionSwitchesWhileATerminalIsVisible() async throws {
        try await openSessionWithTerminal()
        element("composer-field").click()
        XCTAssertTrue(waitForFocus(element("composer-field"), true))

        element("session-row-b").click()
        // Session B is showing once A's surfaces are gone (B has no terminal and a fresh composer).
        XCTAssertTrue(element("terminal-surface").waitForNonExistence(timeout: 10), "session B should be showing")
        element("session-row-a").click()

        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
        XCTAssertTrue(waitForFocus(element("composer-field"), true), "the composer should be focused again")
        XCTAssertFalse(hasKeyboardFocus(element("terminal-surface")), "the visible terminal must not steal focus")
    }

    func testTheTerminalKeepsFocusAcrossSessionSwitches() async throws {
        try await openSessionWithTerminal()
        element("terminal-surface").click()
        XCTAssertTrue(waitForFocus(element("terminal-surface"), true))

        element("session-row-b").click()
        // Session B is showing once A's surfaces are gone (B has no terminal and a fresh composer).
        XCTAssertTrue(element("terminal-surface").waitForNonExistence(timeout: 10), "session B should be showing")
        element("session-row-a").click()

        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
        XCTAssertTrue(waitForFocus(element("terminal-surface"), true), "the terminal should be focused again")
        XCTAssertFalse(hasKeyboardFocus(element("composer-field")))
    }
}
