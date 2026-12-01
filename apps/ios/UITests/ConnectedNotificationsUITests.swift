import XCTest

/// Connected notifications (#438): a session the phone isn't showing asks for a tool approval (the harness's `prompt`,
/// sent once the app is linked: notifications are live only); the app posts it and its Allow answers it in place. Under
/// `-UITesting` the app's stand-in centre lists what it posted (`debug.notification`, label = title + body) with one
/// button per action (`debug.notification.<action id>`) that goes through the same response path as the system's
/// banner. The system banner itself (Springboard, Face ID) is a manual check.
final class ConnectedNotificationsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testAToolApprovalNotifiesAndItsAllowAnswersIt() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-asks").waitForExistence(timeout: 30), app.debugDescription)
        let asks = try XCTUnwrap(fixture.sessions.first { $0.name == "asks" })
        try await harness.prompt(fixture, session: asks.id, text: FixtureSpec.FakeTurn.approval.prompt)

        let notification = element(app, "debug.notification")
        XCTAssertTrue(notification.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(notification.label.contains("Approval needed: Bash"), notification.label)
        XCTAssertTrue(notification.label.contains("asks"), notification.label)
        XCTAssertTrue(element(app, "debug.notification.reply").exists, "a tool approval takes a reply too")
        element(app, "debug.notification.approval.allow").tap()

        // Answered: the approval is withdrawn and the turn runs on to its end, which (the session still not shown)
        // notifies in its place.
        let approval = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Approval needed'")).firstMatch
        let gone = NSPredicate(format: "exists == false")
        await fulfillment(of: [expectation(for: gone, evaluatedWith: approval)], timeout: 30)
        let finished = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Finished.'")).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 30), app.debugDescription)
        element(app, "session-row-asks").tap()
        let transcript = app.collectionViews["transcript"].firstMatch
        XCTAssertTrue(transcript.waitForExistence(timeout: 10), app.debugDescription)
        let done = transcript.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'made-by-bash.txt'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 30), app.debugDescription)
    }

    /// #1130: the host went away before the Allow: the answer gives up within its budget and a follow-up says so, in
    /// the approval's place, with no actions (a tap opens the session).
    func testAnAllowThatCantReachItsHostSaysSo() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-asks").waitForExistence(timeout: 30), app.debugDescription)
        let asks = try XCTUnwrap(fixture.sessions.first { $0.name == "asks" })
        try await harness.prompt(fixture, session: asks.id, text: FixtureSpec.FakeTurn.approval.prompt)
        let notification = element(app, "debug.notification")
        XCTAssertTrue(notification.waitForExistence(timeout: 30), app.debugDescription)

        try await harness.stop(fixture)
        XCTAssertTrue(element(app, "host-state").waitForExistence(timeout: 30), "the host never showed as gone")
        element(app, "debug.notification.approval.allow").tap()

        let followUp = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Couldn\\'t reach'")).firstMatch
        XCTAssertTrue(followUp.waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertFalse(element(app, "debug.notification.approval.allow").exists, "the follow-up takes no actions")
    }
}
