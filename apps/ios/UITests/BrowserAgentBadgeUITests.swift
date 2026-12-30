import XCTest

/// #1681: the badge over a page the person holds, and Hand Back. The fixture has no browser host, so the page counts as shown
/// by a launch argument and no agent can drive it: who drives, Take Over's side of the button and the glow are
/// `BrowserDriverBadgeTests`, `BrowserAgentGlowDrawingTests`, `BrowserAgentGlowTests` and a manual check.
final class BrowserAgentBadgeUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openHeldPage(textSize: String? = nil) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let session = try XCTUnwrap(fixture.sessions.first { $0.name == "feature" })
        try await harness.openBrowser(fixture, session: session.id, url: "https://a.test/", held: true)
        let app = launchApp(pairedWith: fixture, textSize: textSize, showsBrowserPage: true)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        if !element(app, "browser-surface").waitForExistence(timeout: 5) {
            openTabsMenu(app)
            app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'a.test'")).firstMatch.tap()
        }
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)
        return app
    }

    private func keepShot(_ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testAHeldPageSaysSoInBothPlacesAndIsHandedBack() async throws {
        let app = try await openHeldPage()
        let badge = element(app, "browser-agent-badge"), handBack = element(app, "browser-hand-back")
        XCTAssertTrue(handBack.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(badge.label, "You have this page")
        XCTAssertGreaterThanOrEqual(handBack.frame.height, 44)
        XCTAssertLessThan(handBack.frame.maxY, element(app, "browser-back").frame.minY, "clear of the capsule")
        XCTAssertGreaterThanOrEqual(badge.frame.minY, element(app, "workspace.tabs").frame.maxY, "below the nav bar")
        keepShot(app)

        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        let exit = element(app, "workspace.fullScreen.exit")
        XCTAssertTrue(exit.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(handBack.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThan(badge.frame.minY, exit.frame.maxY, "clear of the pill")
        XCTAssertGreaterThan(badge.frame.minY, app.frame.midY, "at the bottom")
        keepShot(app)
        element(app, "browser-fullscreen-url-field").tap()
        XCTAssertTrue(handBack.waitForNonExistence(timeout: 10), "gone while an address is typed: \(app.debugDescription)")
        exit.tap()
        XCTAssertTrue(element(app, "workspace.fullScreen").waitForNonExistence(timeout: 10), app.debugDescription)

        XCTAssertTrue(handBack.waitForExistence(timeout: 10), "back in the pane: \(app.debugDescription)")
        handBack.tap()
        XCTAssertTrue(handBack.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(badge.exists, "nobody drives until an agent acts")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testTheLargestTextStacksTheBadgeOnScreen() async throws {
        let app = try await openHeldPage(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let badge = element(app, "browser-agent-badge"), handBack = element(app, "browser-hand-back")
        XCTAssertTrue(handBack.waitForExistence(timeout: 10), app.debugDescription)
        keepShot(app)
        XCTAssertGreaterThanOrEqual(handBack.frame.minY, badge.frame.maxY - 1, "the button goes below")
        for frame in [badge.frame, handBack.frame] {
            XCTAssertTrue(app.frame.contains(frame), "\(frame)")
        }
        handBack.tap()
        XCTAssertTrue(handBack.waitForNonExistence(timeout: 10), app.debugDescription)
    }
}
