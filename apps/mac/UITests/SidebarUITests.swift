import XCTest

final class SidebarUITests: PercolatorUITestCase {
    @MainActor func testSidebarListsProjectsAndSessionsAndSelectingOneShowsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-main").exists)
        XCTAssertTrue(element("session-row-feature").exists)

        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForWindowTitle("feature")
    }

    @MainActor func testCreatingASessionFromTheProjectHeaderAddsAndSelectsIt() async throws {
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

    @MainActor func testTheSidebarFilterNarrowsTheList() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        let search = app.searchFields.firstMatch
        search.click()
        search.typeText("feat")
        XCTAssertTrue(element("session-row-feature").exists)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("session-row-main"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    /// The detail's navigation title leads the window title (the project follows as the subtitle).
    private func waitForWindowTitle(_ title: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "title BEGINSWITH %@", title), object: app.windows.firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed)
    }
}
