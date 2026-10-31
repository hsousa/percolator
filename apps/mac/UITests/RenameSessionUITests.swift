import XCTest

/// Rename Session (#209) from the sidebar row's context menu: the name, and a worktree session's branch (a taken one is
/// refused inline, the sheet stays open); Cancel changes nothing.
final class RenameSessionUITests: PercolatorUITestCase {
    /// Opens the row's Rename… sheet and waits for its name field.
    private func openRename(_ row: String) {
        let session = element("session-row-\(row)")
        XCTAssertTrue(session.waitForExistence(timeout: 20))
        session.rightClick()
        // The menu item by its id, else by its title (a context menu's item may not carry the SwiftUI identifier).
        let byID = element("session-menu-rename")
        let rename = byID.waitForExistence(timeout: 5) ? byID : app.menuItems["Rename…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "the row's menu has no Rename…")
        rename.click()
        XCTAssertTrue(element("rename-session-name").waitForExistence(timeout: 5))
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
        let save = element("rename-session-save")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed, "Save never enabled")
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
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openRename("main")
        XCTAssertFalse(element("rename-session-branch").exists, "a project-folder session has a branch to rename")
        replace("rename-session-name", with: "Renamed")
        save()

        waitUntilGone("rename-session-name")
        XCTAssertTrue(element("session-row-Renamed").waitForExistence(timeout: 20), "the sidebar doesn't show the new name")
        waitUntilGone("session-row-main")
    }

    func testCancelLeavesTheName() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openRename("main")
        replace("rename-session-name", with: "Never Saved")
        element("rename-session-cancel").click()

        waitUntilGone("rename-session-name")
        XCTAssertTrue(element("session-row-main").exists)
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
        replace("rename-session-branch", with: "feature-renamed")
        save()

        waitUntilGone("rename-session-name")
        waitForWindowTitle(containing: "· feature-renamed")
        XCTAssertTrue(element("session-row-feature").exists, "renaming the branch changed the name")
    }

    func testATakenBranchShowsAnError() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        try daemon.seedBranch("taken", in: seed.repo)
        launchApp()
        openRename("feature")
        replace("rename-session-branch", with: "taken")
        save()

        XCTAssertTrue(element("rename-session-error").waitForExistence(timeout: 10), "a taken branch wasn't refused")
        XCTAssertTrue(element("rename-session-save").exists, "the sheet closed on a refusal")
    }
}
