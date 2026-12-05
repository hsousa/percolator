import XCTest

/// The demo (#485, #1183: the shared demo world): no host, no fixture daemon. "See a Demo" opens the app against the stand-in daemon in this process;
/// the `Shame the Snooze Button` agent's `git push` approval is answered and its turn finishes; a real pairing is one tap from the bar.
final class DemoUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITesting"]
        app.launch()
        return app
    }

    func testTheDemoOpensAndAnApprovalCanBeAllowed() throws {
        let app = launch()
        let demo = app.buttons["sessions.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10), app.debugDescription)
        demo.tap()

        XCTAssertTrue(element(app, "demo.bar").waitForExistence(timeout: 15), app.debugDescription)
        let waiting = element(app, "session-row-Shame the Snooze Button")
        XCTAssertTrue(waiting.waitForExistence(timeout: 15), app.debugDescription)
        waiting.tap()

        let allow = element(app, "approval-allow")
        XCTAssertTrue(allow.waitForExistence(timeout: 15), app.debugDescription)
        allow.tap()
        // The push goes through, the agent says so; the card is gone.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "went through")).firstMatch
            .waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(allow.exists)
    }

    /// #1194: a waiting session opened after another session's agent tab shows its card, as it does opened first.
    func testAWaitingCardShowsWhenOpenedAfterAnotherSession() throws {
        let app = launch()
        app.buttons["sessions.demo"].tap()
        XCTAssertTrue(element(app, "demo.bar").waitForExistence(timeout: 15), app.debugDescription)

        open(app, "Raise the Honk Limit to 11")
        XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 15), app.debugDescription)
        back(app)

        open(app, "Shame the Snooze Button")
        XCTAssertTrue(element(app, "approval-allow").waitForExistence(timeout: 15), app.debugDescription)
        back(app)

        open(app, "Lost Pigeon Delivery Limits")
        XCTAssertTrue(element(app, "question-card").waitForExistence(timeout: 15), app.debugDescription)
    }

    private func open(_ app: XCUIApplication, _ session: String) {
        let row = element(app, "session-row-\(session)")
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        row.tap()
    }

    /// Back to the sessions list (compact: the pushed detail pops).
    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "sessions.list").waitForExistence(timeout: 10), app.debugDescription)
    }

    func testTheBarLeadsToPairing() throws {
        let app = launch()
        app.buttons["sessions.demo"].tap()
        let pair = app.buttons["demo.pair"]
        XCTAssertTrue(pair.waitForExistence(timeout: 15), app.debugDescription)
        pair.tap()
        XCTAssertTrue(element(app, "pair.close").waitForExistence(timeout: 10), app.debugDescription)
    }
}
