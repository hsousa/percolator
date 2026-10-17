import XCTest

final class DiffUITests: PercolatorUITestCase {
    @MainActor func testTheDiffTabShowsTheChangedFilesAndFollowsNewChanges() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("diff-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("diff-file-README.md").waitForExistence(timeout: 10))
        XCTAssertTrue(element("diff-file-view").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["changed"].waitForExistence(timeout: 10))

        // A new file written while the tab is open appears without any action.
        try "x\n".write(to: seed.repo.appending(path: "Added.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(element("diff-file-Added.txt").waitForExistence(timeout: 15))
    }

    @MainActor func testACleanWorkspaceShowsTheEmptyState() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("diff-empty").waitForExistence(timeout: 10))
    }
}
