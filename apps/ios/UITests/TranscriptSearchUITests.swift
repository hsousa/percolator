import XCTest

/// A transcript hit in the palette (#1085, the Mac's #871): picking it shows the session, opens the agent and scrolls to
/// the message, paging older rows in when the snapshot doesn't hold it.
final class TranscriptSearchUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func transcript(_ app: XCUIApplication) -> XCUIElement { app.collectionViews["transcript"].firstMatch }

    private func transcriptText(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        transcript(app).descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// In the transcript's viewport (drawn rows aren't `isHittable` to XCUITest: frames, as `AgentTabUITests`).
    private func isShown(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return transcript(app).frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func waitShown(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval = 30) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isShown(element, in: app) {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return true
    }

    func testPickingATranscriptHitShowsTheMessage() async throws {
        // 60 paragraphs after six 1 MB thoughts: the snapshot holds the newest rows only.
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .long))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))

        let button = element(app, "shell.palette")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let field = element(app, "palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("Paragraph 3")

        let hit = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-transcript:' AND label CONTAINS 'Paragraph 3.'")).firstMatch
        // The turn is searchable once it is written; a keystroke later asks again.
        if !hit.waitForExistence(timeout: 10) {
            field.typeText("\u{8}3")
        }
        XCTAssertTrue(hit.waitForExistence(timeout: 20), app.debugDescription)
        hit.tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 10), "picking a hit closes the palette")
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        let message = transcriptText(app, containing: "Paragraph 3.")
        XCTAssertTrue(waitShown(message, in: app), app.debugDescription)
        XCTAssertFalse(isShown(transcriptText(app, containing: "so I couldn"), in: app), "still at the newest row")
    }
}
