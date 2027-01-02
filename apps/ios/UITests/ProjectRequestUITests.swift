import XCTest

/// A project the agent asks for (#1732), answered on the phone: the card in its chat, the location picker over it, Allow and
/// Deny. Same ids as the Mac's `ProjectRequestUITests`.
final class ProjectRequestUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, _ text: String = "", timeout: TimeInterval = 20) -> Bool {
        let predicate = NSPredicate(format: format, text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func openCard(_ ask: FixtureSpec.ProjectAsk) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(
            project: "demo", sessions: ["main"], fakeClaudeTurn: .text, folders: ["other"], projectRequest: ask))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "project-request").waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    func testThePickerOpensFromTheCardAndAllowClones() async throws {
        let app = try await openCard(.init(url: "https://git.test/acme/other", reason: "The fix belongs there."))
        XCTAssertTrue(element(app, "project-request-reason").label.contains("As described by the agent: The fix belongs there."))
        let destination = element(app, "project-request-destination")
        XCTAssertTrue(wait(destination, "label CONTAINS %@", "already exists"), app.debugDescription)
        XCTAssertFalse(element(app, "project-request-allow").isEnabled, "Allow is offered over a folder that isn't empty")

        element(app, "project-request-location").tap()
        let path = element(app, "location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wait(path, "value CONTAINS %@", "repos"))
        let parent = try XCTUnwrap(path.value as? String)
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        path.typeText("/clones")
        XCTAssertTrue(wait(path, "value CONTAINS %@", parent + "/clones"), path.debugDescription)
        XCTAssertTrue(wait(element(app, "location-picker-status"), "label CONTAINS %@", "will be created"), app.debugDescription)
        element(app, "location-picker-choose").tap()
        XCTAssertTrue(path.waitForNonExistence(timeout: 10), "the picker stayed")
        XCTAssertTrue(wait(destination, "label CONTAINS %@", "clones/other will be created"), app.debugDescription)
        capture(app, "project-request-clone")
        let allow = element(app, "project-request-allow")
        XCTAssertTrue(wait(allow, "isEnabled == true"), "Allow never armed")
        allow.tap()
        XCTAssertTrue(element(app, "project-request").waitForNonExistence(timeout: 30), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Other").waitForExistence(timeout: 20), "the cloned project isn't listed")
    }

    func testDenyEndsTheCard() async throws {
        let app = try await openCard(.init(folder: "other", reason: "It is used here."))
        XCTAssertTrue(element(app, "project-request-folder").label.contains("repos/other"), app.debugDescription)
        capture(app, "project-request-folder")
        let deny = element(app, "project-request-deny")
        XCTAssertTrue(wait(deny, "isEnabled == true"), "Deny never armed")
        deny.tap()
        XCTAssertTrue(element(app, "project-request").waitForNonExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "project-header-Other").exists, "a denied folder was added")
    }
}
