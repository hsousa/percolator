import XCTest

/// Links and the long-press menu on the drawn transcript (#985) against a fixture whose reply is "Read the manual
/// first.", "the manual" linking to `ftp://example.com/manual.txt` (a non-web link: a tap asks before it leaves the app).
/// Drawn rows are never hittable to XCUITest (#643 E): touches go to coordinates in the reply's text region.
final class TranscriptLinksUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func reply(_ app: XCUIApplication) -> XCUIElement {
        app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Read the manual first.'")).firstMatch
    }

    private func openReply() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .link))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply(app).waitForExistence(timeout: 20), "no reply: \(app.debugDescription)")
        return app
    }

    /// On "Read" (the region's first word) and on "manual" (inside the link), from the region's leading edge.
    private func onRead(_ app: XCUIApplication) -> XCUICoordinate { at(app, x: 12) }
    private func onLink(_ app: XCUIApplication) -> XCUICoordinate { at(app, x: 75) }

    private func at(_ app: XCUIApplication, x: CGFloat) -> XCUICoordinate {
        let reply = reply(app)
        return reply.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: x, dy: 0))
    }

    func testALongPressOnAReplyOffersItsActionsAndOverALinkTheLinksFirst() async throws {
        let app = try await openReply()
        onRead(app).press(forDuration: 1)
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(element(app, "transcript-link-open").exists, "no link under the press")
        app.buttons["Copy"].tap()
        XCTAssertTrue(app.buttons["Copy"].waitForNonExistence(timeout: 5))

        onLink(app).press(forDuration: 1)
        let open = element(app, "transcript-link-open")
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "transcript-link-copy").exists)
        XCTAssertTrue(app.buttons["Copy"].exists, "the message's actions follow")
        XCTAssertTrue(app.staticTexts["ftp://example.com/manual.txt"].exists, "the menu names where it goes")
        open.tap()
        XCTAssertTrue(app.alerts["Open this link?"].waitForExistence(timeout: 5), app.debugDescription)
        app.alerts.buttons["Cancel"].tap()
    }

    func testTappingANonWebLinkAsksFirst() async throws {
        let app = try await openReply()
        onRead(app).tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "a tap beside the link opens nothing")
        onLink(app).tap()
        let alert = app.alerts["Open this link?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'ftp://example.com/manual.txt'")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }
}
