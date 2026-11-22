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
        XCTAssertTrue(element(app, "session-row-demo").exists, "the home has no row of its own (#892)")
    }

    /// Tapping a project header pushes its page (#892): its archived sessions, Restore puts one back and opens it; the
    /// page also shows beside the list at regular width. Restore is tapped at compact width: under `debug.sizeClass`
    /// (a forced split on an iPhone) the detail column takes no taps.
    func testTheHeaderOpensTheProjectPageAndRestoreWorksThere() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature", "fix"], archived: ["fix"]))
        let fix = try XCTUnwrap(fixture.sessions.first { $0.name == "fix" })
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-feature").waitForExistence(timeout: 30))
        XCTAssertFalse(element(app, "session-row-fix").exists, "an archived session is listed")

        element(app, "project-header-demo").tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10), "the header didn't open the project page")
        XCTAssertTrue(element(app, "project-defaults").exists)
        let restore = app.buttons["project-restore-\(fix.id)"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10), "the archived session isn't on the page")

        let toggle = app.buttons["debug.sizeClass"]
        toggle.tap()
        XCTAssertTrue(element(app, "project-header-demo").waitForExistence(timeout: 10), "the list didn't show beside the page")
        XCTAssertTrue(element(app, "project-page").exists, "the page left at regular width")
        toggle.tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 10), "the page left at compact width")

        restore.tap()
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10), "the restored session didn't open")
        XCTAssertTrue(detail.label.contains("fix"), detail.label)
        toggle.tap()
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10), "the restored session isn't listed")
    }

    /// A group's projects share one card under its header; a top-level project gets a card of its own (#621).
    func testAGroupsProjectsShareOneCard() async throws {
        let fixture = try await startFixture(FixtureSpec(
            project: "loose", sessions: ["main", "fix"], group: .init(name: "Work", projects: ["alpha", "beta"])))
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10))

        func cell(_ id: String) -> XCUIElement { app.cells.containing(.any, identifier: id).firstMatch }
        let alpha = cell("project-header-alpha"), beta = cell("project-header-beta"), loose = cell("project-header-loose")
        XCTAssertTrue(alpha.exists && beta.exists && loose.exists)
        // Each project lists its home under its header (#892): beta follows alpha's home row in the same card.
        let alphaHome = cell("session-row-alpha")
        XCTAssertTrue(alphaHome.exists, "alpha's home has no row")
        XCTAssertLessThan(abs(beta.frame.minY - alphaHome.frame.maxY), 1.5, "the group's projects are in separate cards")
        XCTAssertGreaterThan(loose.frame.minY - beta.frame.maxY, 10, "the top-level project shares the group's card")

        header.tap()
        XCTAssertTrue(element(app, "project-header-alpha").waitForNonExistence(timeout: 5), "a collapsed group's card shows")
        XCTAssertFalse(element(app, "project-header-beta").exists)
        XCTAssertTrue(element(app, "project-header-loose").exists)
        XCTAssertEqual(header.value as? String, "collapsed")
        header.tap()
        XCTAssertTrue(element(app, "project-header-alpha").waitForExistence(timeout: 5))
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
