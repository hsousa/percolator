import XCTest

/// Rename Session (#867) from the sidebar row's context menu, as a palette step: the name, and a worktree session's
/// branch (a bad one shows its problem live, a taken one is refused inline, the palette stays open); Esc changes nothing.
final class RenameSessionUITests: PercolatorUITestCase {
    /// Opens the row's Rename… palette step and waits for its name field.
    private func openRename(_ row: String) {
        let session = element("session-row-\(row)")
        XCTAssertTrue(session.waitForExistence(timeout: 20))
        session.rightClick()
        // The menu item by its id, else by its title (a context menu's item may not carry the SwiftUI identifier).
        let byID = element("session-menu-rename")
        let rename = byID.waitForExistence(timeout: 5) ? byID : app.menuItems["Rename…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "the row's menu has no Rename…")
        rename.click()
        XCTAssertTrue(element("palette-form-field-name").waitForExistence(timeout: 5))
    }

    /// Replaces the field's text with `text`.
    private func replace(_ identifier: String, with text: String) {
        let field = element(identifier)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no \(identifier)")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    private func save() {
        let save = element("palette-form-submit")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed, "Rename never enabled")
        save.click()
    }

    private func waitForWindowTitle(containing text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title CONTAINS %@", text), object: window)
        XCTAssertEqual(
            XCTWaiter().wait(for: [shown], timeout: timeout), .completed, "window title is \"\(window.title)\", without \"\(text)\"",
            file: file, line: line)
    }

    func testRenamingASessionUpdatesTheSidebar() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openRename("feature")
        replace("palette-form-field-name", with: "Renamed")
        save()

        waitUntilGone("palette-form-field-name")
        XCTAssertTrue(element("session-row-Renamed").waitForExistence(timeout: 20), "the sidebar doesn't show the new name")
        waitUntilGone("session-row-feature")
    }

    func testCancelLeavesTheName() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openRename("feature")
        replace("palette-form-field-name", with: "Never Saved")
        element("palette-form-field-name").typeKey(.escape, modifierFlags: [])

        waitUntilGone("palette-form-field-name")
        XCTAssertTrue(element("session-row-feature").exists)
        XCTAssertFalse(element("session-row-Never Saved").exists)
    }

    func testRenamingAWorktreeSessionsBranch() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.click()
        waitForWindowTitle("feature")
        openRename("feature")
        replace("palette-form-field-branch", with: "feature-renamed")
        save()

        waitUntilGone("palette-form-field-name")
        waitForWindowTitle(containing: "· feature-renamed")
        XCTAssertTrue(element("session-row-feature").exists, "renaming the branch changed the name")
    }

    func testABadBranchShowsItsProblemAndDisablesRename() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openRename("feature")
        replace("palette-form-field-branch", with: "bad name")

        XCTAssertTrue(element("palette-form-problem-branch").waitForExistence(timeout: 5), "no live branch problem")
        XCTAssertFalse(element("palette-form-submit").isEnabled, "Rename was enabled with a bad branch")
    }

    func testTabMovesFromTheNameToTheBranch() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openRename("feature")
        element("palette-form-field-name").typeKey(.tab, modifierFlags: [])
        app.typeText("-x")

        let branch = element("palette-form-field-branch")
        XCTAssertTrue((branch.value as? String)?.hasSuffix("-x") == true, "⇥ didn't move the focus to Branch: \(String(describing: branch.value))")
    }

    func testATakenBranchShowsAnError() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        try daemon.seedBranch("taken", in: seed.repo)
        launchApp()
        openRename("feature")
        replace("palette-form-field-branch", with: "taken")
        save()

        XCTAssertTrue(element("palette-form-error").waitForExistence(timeout: 10), "a taken branch wasn't refused")
        XCTAssertTrue(element("palette-form-submit").exists, "the palette closed on a refusal")
    }
}
