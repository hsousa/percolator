import XCTest

/// The sessions list (#434) against a fixture daemon: the shown host's projects and sessions, search, the host button
/// and its list, and a selection kept across a live compact <-> regular switch.
final class SessionsListUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Launched paired with a fixture of `demo` (home) + `feature` + `fix`, waiting until its sessions are listed.
    private func launchListing() async throws -> XCUIApplication {
        try await launchListingFixture().app
    }

    private func launchListingFixture() async throws -> (app: XCUIApplication, fixture: Fixture) {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature", "fix"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected · 3 sessions").waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "session-row-feature").waitForExistence(timeout: 10))
        return (app, fixture)
    }

    func testListsTheProjectWithItsSessions() async throws {
        let app = try await launchListing()
        XCTAssertTrue(element(app, "project-header-demo").exists)
        XCTAssertTrue(element(app, "session-row-fix").exists)
        XCTAssertFalse(element(app, "session-row-demo").exists, "the home is the project's header, not a row")
    }

    func testSearchNarrowsTheList() async throws {
        let app = try await launchListing()
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("feat")
        let fix = element(app, "session-row-fix")
        XCTAssertTrue(fix.waitForNonExistence(timeout: 5), "a session that doesn't match stays listed")
        XCTAssertTrue(element(app, "session-row-feature").exists)
        XCTAssertTrue(element(app, "project-header-demo").exists)
    }

    func testTheHostButtonListsTheHostAndOffersPairingAndManagement() async throws {
        let app = try await launchListing()
        let button = app.buttons["host-button"]
        XCTAssertTrue(button.exists)
        button.tap()
        XCTAssertTrue(element(app, "host-popover").waitForExistence(timeout: 5))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'host-row-'")).firstMatch
        XCTAssertTrue(row.exists)
        XCTAssertEqual(row.value as? String, "selected")
        XCTAssertTrue(app.buttons["host-add"].exists)
        app.buttons["host-manage"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5), "Manage Hosts… opens Settings")
    }

    /// The host goes away (regular width, a session open): the list gives way to the host's state with Retry and the
    /// open session to an unavailable note, never its last-known sessions.
    func testAHostThatGoesAwayShowsItsStateNotItsSessions() async throws {
        let (app, fixture) = try await launchListingFixture()
        element(app, "session-row-feature").tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        app.buttons["debug.sizeClass"].tap()
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10))

        try await harness.stop(fixture)
        XCTAssertTrue(element(app, "host-state").waitForExistence(timeout: 30), "the host's state doesn't show")
        XCTAssertTrue(app.buttons["host-state-retry"].exists)
        XCTAssertFalse(element(app, "session-row-feature").exists, "a disconnected host's sessions are listed")
        XCTAssertTrue(element(app, "session.unavailable").waitForExistence(timeout: 10), "the session still shows as live")
        XCTAssertFalse(element(app, "session.detail").exists)
    }

    func testTheSelectionSurvivesASizeClassChange() async throws {
        let app = try await launchListing()
        element(app, "session-row-feature").tap()
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.label.contains("feature"), detail.label)

        // Regular width: the list shows beside the same detail.
        let toggle = app.buttons["debug.sizeClass"]
        toggle.tap()
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10), "the list didn't show beside the detail")
        XCTAssertTrue(detail.exists)
        XCTAssertTrue(detail.label.contains("feature"), detail.label)

        // Back to compact: still on that session.
        toggle.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.label.contains("feature"), detail.label)
    }
}
