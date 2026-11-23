import PercolatorProtocol
import XCTest

/// Back / Forward through the sessions a window visited (⌘[ / ⌘]) and Previous / Next Session in sidebar order
/// (⇧⌘[ / ⇧⌘]) (#367).
final class NavigationShortcutsUITests: PercolatorUITestCase {
    private func launch(_ names: [String]) async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"] + names)
        launchApp()
    }

    private func show(_ name: String) {
        let row = element("session-row-\(name)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
        row.click()
        waitForWindowTitle(name)
    }

    func testBackAndForwardWalkTheVisitedSessions() async throws {
        try await launch(["one", "two", "three"])
        show("one")
        show("two")
        show("three")
        app.typeKey("[", modifierFlags: .command)
        waitForWindowTitle("two")
        app.typeKey("[", modifierFlags: .command)
        waitForWindowTitle("one")
        app.typeKey("]", modifierFlags: .command)
        waitForWindowTitle("two")
        app.typeKey("]", modifierFlags: .command)
        waitForWindowTitle("three")
    }

    /// Previous goes to the session above in the sidebar, Next back down: the order is the sidebar's, not the visits'.
    func testPreviousAndNextSessionFollowTheSidebar() async throws {
        try await launch(["one", "two"])
        show("two")
        show("one")
        app.typeKey("]", modifierFlags: [.command, .shift])
        waitForWindowTitle("two")
        app.typeKey("[", modifierFlags: [.command, .shift])
        waitForWindowTitle("one")
    }

    func testSessionMenuShowsTheShortcuts() async throws {
        try await launch(["one", "two"])
        show("one")
        show("two")
        app.menuBars.menuBarItems["Session"].click()
        for title in ["Back", "Forward", "Next Session", "Previous Session"] {
            XCTAssertTrue(app.menuItems[title].waitForExistence(timeout: 5), "no \(title) item")
        }
        XCTAssertTrue(app.menuItems["Back"].isEnabled, "Back is disabled with a visited session behind")
        XCTAssertFalse(app.menuItems["Forward"].isEnabled, "Forward is enabled with nothing ahead")
        app.typeKey(.escape, modifierFlags: [])
    }
}
