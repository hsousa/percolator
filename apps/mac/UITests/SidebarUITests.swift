import XCTest

final class SidebarUITests: PercolatorUITestCase {
    func testSidebarListsProjectsAndSessionsAndSelectingOneShowsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(homeHeader().waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-feature").exists)
        // The home is the header, not a row of its own.
        XCTAssertFalse(element("session-row-demo").exists)

        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForWindowTitle("feature")

        selectHome()
        waitForHomeTitle()
    }

    func testCreatingASessionFromTheProjectHeaderAddsAndSelectsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        newSessionButton().click()
        // Prompt first (#209); a name alone still creates a session (no prompt is sent).
        let prompt = element("new-session-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertLessThan(prompt.frame.minY, name.frame.minY, "the prompt isn't above the name")
        XCTAssertFalse(element("new-session-create").isEnabled, "Create is enabled with neither a prompt nor a name")
        name.click()
        name.typeText("scratch")
        // Return in a field doesn't create (⌘↩ does): the sheet stays until Create.
        name.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("new-session-create").exists, "plain Return created the session")
        element("new-session-create").click()

        XCTAssertTrue(element("session-row-scratch").waitForExistence(timeout: 20))
        waitForWindowTitle("scratch")
    }

    func testTheNewSessionSheetPreviewsTheWorkspaceAndBranch() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        newSessionButton().click()
        // A prompt and no name: the name and the branch are previewed from the prompt.
        let prompt = element("new-session-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.click()
        prompt.typeText("Fix login")
        let name = element("new-session-name")
        let named = expectation(for: NSPredicate(format: "placeholderValue == 'Fix login'"), evaluatedWith: name)
        await fulfillment(of: [named], timeout: 10)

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

        newSessionButton().click()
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
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "other"])
        launchApp()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        let search = app.searchFields.firstMatch
        search.click()
        search.typeText("feat")
        XCTAssertTrue(element("session-row-feature").exists)
        waitUntilGone("session-row-other")
        // The section of a matching row keeps its header.
        XCTAssertTrue(homeHeader().exists)
    }

    /// The sidebar lists live sessions only (#216): an archived one is in the project's Home history instead.
    func testAnArchivedSessionIsListedInHomeHistoryNotTheSidebar() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "other"])
        try await daemon.archive(seed.sessions[1])
        launchApp()

        XCTAssertTrue(element("session-row-other").waitForExistence(timeout: 20))
        XCTAssertFalse(element("session-row-feature").exists, "an archived session is listed in the sidebar")

        selectHome()
        XCTAssertTrue(element("home-history").waitForExistence(timeout: 10))
        XCTAssertTrue(element("home-history-row-\(seed.sessions[1].id.description)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("home-history-row-\(seed.sessions[2].id.description)").exists, "a live session is in the history")
        XCTAssertFalse(element("session-row-feature").exists)
    }

    /// A home never prompted (its agent unused) has the one-line header: tile and name, no state, no subtitle, so its
    /// label is the project's name alone. Once a prompt runs there the header is the home's full row: its label gains
    /// the state ("Working": the fake turn never ends).
    func testProjectHeaderIsMinimalUntilHomeIsUsed() async throws {
        try installWorkingFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        let header = homeHeader()
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        XCTAssertEqual(header.label, "demo", "a fresh home's header isn't minimal")

        selectHomeAgent()
        sendPrompt("hello")
        let working = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'demo, Working'"), object: header)
        XCTAssertEqual(XCTWaiter().wait(for: [working], timeout: 20), .completed, "the used home's header is not full: \"\(header.label)\"")
    }
}
