import XCTest

final class SidebarUITests: PercolatorUITestCase {
    func testSidebarListsProjectsAndSessionsAndSelectingOneShowsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-main").exists)
        XCTAssertTrue(element("session-row-feature").exists)

        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForWindowTitle("feature")
    }

    func testCreatingASessionFromTheProjectHeaderAddsAndSelectsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        XCTAssertTrue(element("new-session-demo").waitForExistence(timeout: 20))
        element("new-session-demo").click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("scratch")
        element("new-session-create").click()

        XCTAssertTrue(element("session-row-scratch").waitForExistence(timeout: 20))
        waitForWindowTitle("scratch")
    }

    func testTheNewSessionSheetPreviewsTheWorkspaceAndBranch() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        XCTAssertTrue(element("new-session-demo").waitForExistence(timeout: 20))
        element("new-session-demo").click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Fix login")

        let hint = element("new-session-workspace-hint")
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        let says = expectation(
            for: NSPredicate(format: "label == 'Creates a new worktree' OR value == 'Creates a new worktree'"), evaluatedWith: hint)
        await fulfillment(of: [says], timeout: 10)

        element("new-session-workspace-picker").click()
        app.menuItems["New worktree"].click()
        let branch = element("new-session-branch")
        XCTAssertTrue(branch.waitForExistence(timeout: 5))
        let previewed = expectation(for: NSPredicate(format: "placeholderValue CONTAINS 'fix-login'"), evaluatedWith: branch)
        await fulfillment(of: [previewed], timeout: 10)
    }

    func testTheNewSessionSheetFlagsAnInvalidBranchAndBlocksCreate() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        XCTAssertTrue(element("new-session-demo").waitForExistence(timeout: 20))
        element("new-session-demo").click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Fix login")
        element("new-session-workspace-picker").click()
        app.menuItems["New worktree"].click()
        let branch = element("new-session-branch")
        XCTAssertTrue(branch.waitForExistence(timeout: 5))
        branch.click()
        branch.typeText("bad name")

        XCTAssertTrue(element("new-session-branch-error").waitForExistence(timeout: 5))
        XCTAssertFalse(element("new-session-create").isEnabled)

        branch.typeKey("a", modifierFlags: .command)
        branch.typeText("good-name")
        waitUntilGone("new-session-branch-error")
        XCTAssertTrue(element("new-session-create").isEnabled)
    }

    func testTheSidebarFilterNarrowsTheList() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        let search = app.searchFields.firstMatch
        search.click()
        search.typeText("feat")
        XCTAssertTrue(element("session-row-feature").exists)
        waitUntilGone("session-row-main")
    }

    func testShowArchivedListsAnArchivedSessionAndHidingItDropsItsSelection() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        try await daemon.archive(seed.sessions[1])
        launchApp()

        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        XCTAssertFalse(element("session-row-feature").exists)
        let toggle = element("show-archived-demo")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 5))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForWindowTitle("feature")

        element("show-archived-demo").click()
        waitUntilGone("session-row-feature")
        waitUntilGone("workspace")
        XCTAssertTrue(element("session-row-main").exists)
    }
}
