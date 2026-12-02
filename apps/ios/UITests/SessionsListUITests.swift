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

    /// A flat list, as the Mac sidebar (#976): no cards, a group's header and projects full width, a project that
    /// follows another set apart by air inside its own cell; collapsing the group hides its projects.
    func testGroupAndProjectsListFlat() async throws {
        let fixture = try await startFixture(FixtureSpec(
            project: "loose", sessions: ["main", "fix"], group: .init(name: "Work", projects: ["alpha", "beta"])))
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "group-header-Work")
        XCTAssertTrue(header.waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10))

        func cell(_ id: String) -> XCUIElement { app.cells.containing(.any, identifier: id).firstMatch }
        let alpha = cell("project-header-alpha"), beta = cell("project-header-beta"), loose = cell("project-header-loose")
        XCTAssertTrue(alpha.exists && beta.exists && loose.exists)
        // Each project lists its home under its header (#892): beta follows alpha's home row.
        let alphaHome = cell("session-row-alpha")
        XCTAssertTrue(alphaHome.exists, "alpha's home has no row")
        let betaHome = cell("session-row-beta")
        XCTAssertEqual(beta.frame.minY, alphaHome.frame.maxY, accuracy: 1, "rows don't touch")
        XCTAssertEqual(loose.frame.minY, betaHome.frame.maxY, accuracy: 1, "rows don't touch")
        XCTAssertEqual(alpha.frame.height, 52, accuracy: 1, "air above the group's first project")
        XCTAssertGreaterThan(beta.frame.height, alpha.frame.height + 5, "no air above a following project")
        XCTAssertEqual(alpha.frame.width, app.windows.firstMatch.frame.width, accuracy: 1, "the rows sit in a card")

        header.tap()
        XCTAssertTrue(element(app, "project-header-alpha").waitForNonExistence(timeout: 5), "a collapsed group's projects show")
        XCTAssertFalse(element(app, "project-header-beta").exists)
        XCTAssertTrue(element(app, "project-header-loose").exists)
        XCTAssertEqual(header.value as? String, "collapsed")
        header.tap()
        XCTAssertTrue(element(app, "project-header-alpha").waitForExistence(timeout: 5))
    }

    /// #976: the tree's rows fill their cells (a project 52pt, a session 44pt, each touching the next), so the trunk
    /// is unbroken; at an accessibility text size they grow with the text and still touch.
    func testTheTreeRowsFillTheirCellsAtEveryTextSize() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature", "fix"]))
        let ids = ["project-header-demo", "session-row-demo", "session-row-feature", "session-row-fix"]
        func frames(_ app: XCUIApplication) -> [CGRect] {
            ids.map { id in
                let cell = app.cells.containing(.any, identifier: id).firstMatch
                XCTAssertTrue(cell.waitForExistence(timeout: 30), "no cell for \(id)")
                return cell.frame
            }.sorted { $0.minY < $1.minY }
        }
        func assertTouching(_ frames: [CGRect]) {
            for (upper, lower) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThan(abs(lower.minY - upper.maxY), 1, "\(frames)")
            }
        }

        var app = launchApp(pairedWith: fixture, textSize: "UICTContentSizeCategoryL")
        let regular = frames(app)
        assertTouching(regular)
        XCTAssertEqual(regular[0].height, 52, accuracy: 1, "\(regular)")
        for row in regular.dropFirst() { XCTAssertEqual(row.height, 44, accuracy: 1, "\(regular)") }
        app.terminate()

        let second = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature", "fix"]))
        app = launchApp(pairedWith: second, textSize: "UICTContentSizeCategoryAccessibilityL")
        let large = frames(app)
        assertTouching(large)
        for (row, small) in zip(large, regular) { XCTAssertGreaterThan(row.height, small.height, "\(large)") }
    }

    /// #977: the header's chevron collapses the project (its row still opens the page) and expands it again; a search
    /// lists a collapsed project's sessions and offers no chevron.
    func testCollapsingAProjectHidesItsSessions() async throws {
        let app = try await launchListing()
        let chevron = app.buttons["project-collapse-demo"]
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        XCTAssertEqual(chevron.value as? String, "expanded")
        XCTAssertGreaterThanOrEqual(min(chevron.frame.width, chevron.frame.height), 44, "\(chevron.frame)")

        chevron.tap()
        let feature = element(app, "session-row-feature")
        XCTAssertTrue(feature.waitForNonExistence(timeout: 5), "a collapsed project's sessions show")
        XCTAssertEqual(chevron.value as? String, "collapsed")
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.label.contains("3"), "no session count: \(header.label)")
        XCTAssertFalse(element(app, "project-page").exists, "the chevron opened the page")

        header.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10), "the row didn't open the page")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(chevron.waitForExistence(timeout: 10))
        XCTAssertEqual(chevron.value as? String, "collapsed")

        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("feat")
        XCTAssertTrue(feature.waitForExistence(timeout: 5), "search skips a collapsed project")
        XCTAssertFalse(chevron.exists, "a search offers a collapse that shows nothing")
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        XCTAssertFalse(feature.exists, "the search expanded the project")

        chevron.tap()
        XCTAssertTrue(feature.waitForExistence(timeout: 5), "expanding didn't restore the sessions")

        // Showing one of its sessions (here from a search) expands a collapsed project.
        chevron.tap()
        XCTAssertTrue(feature.waitForNonExistence(timeout: 5))
        search.tap()
        search.typeText("feat")
        XCTAssertTrue(feature.waitForExistence(timeout: 5))
        feature.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        if !chevron.waitForExistence(timeout: 5) {
            search.tap()
            search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        }
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        XCTAssertEqual(chevron.value as? String, "expanded", "showing a session left its project collapsed")
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 5), "its other sessions stay hidden")
    }

    func testSettingsOpensFromTheBottomBar() async throws {
        let app = try await launchListing()
        let settings = app.buttons["shell.settings"]
        XCTAssertTrue(settings.exists)
        XCTAssertGreaterThan(settings.frame.minY, app.windows.firstMatch.frame.midY, "Settings isn't in the bottom bar")
        XCTAssertLessThan(settings.frame.midX, app.windows.firstMatch.frame.midX, "Settings isn't leading")
        settings.tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        // #105: the notification permission's state and its action (wording: PercolatorUI's tests).
        XCTAssertTrue(element(app, "settings.notifications.state").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.notifications.action"].exists)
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

    /// Back from the background (regular width, a session open): the links closed and dial again, but the list, the
    /// open session and the shown sidebar stay up meanwhile, never the host's "Connecting…" state.
    func testComingBackFromTheBackgroundKeepsTheShownContent() async throws {
        let app = try await launchListing()
        element(app, "session-row-feature").tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        app.buttons["debug.sizeClass"].tap()
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackgroundSuspended, timeout: 30) || app.state == .runningBackground)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertTrue(element(app, "session-row-fix").exists, "the sidebar collapsed or the list gave way to the host state")
        XCTAssertTrue(element(app, "session.detail").exists, "the open session gave way to the host state")
        XCTAssertFalse(element(app, "host-state").exists)
        XCTAssertTrue(hostStatus(app, containing: "Connected · 3 sessions").waitForExistence(timeout: 30), "it never reconnected")
        XCTAssertTrue(element(app, "session-row-fix").exists)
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
