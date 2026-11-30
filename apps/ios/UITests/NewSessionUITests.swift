import XCTest

/// New Session on iOS (#1083) against a fixture daemon: the bottom bar's ✎ and a project header's `+` open the palette
/// on New Session (the shared page, at compact width a sheet rooted on it); Return in its composer creates the session,
/// closes the palette and selects the new session.
final class NewSessionUITests: PercolatorCompanionUITestCase {
    private static let prompt = "Say hello to the phone"
    private static let fixtureSessions = ["demo", "main", "feature", "site"]

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired with a fixture (the recorded fake `claude` answers the first prompt), its sessions listed.
    private func launch(projects: FixtureSpec.Group? = nil, attachFile: URL? = nil) async throws -> XCUIApplication {
        let fixture = try await startFixture(
            FixtureSpec(project: "demo", sessions: ["main", "feature"], group: projects, fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture, attachFile: attachFile)
        XCTAssertTrue(element(app, "session-row-feature").waitForExistence(timeout: 30))
        return app
    }

    /// Types the prompt in New Session's composer and taps Send (Return is a newline on iOS).
    private func create(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let field = element(app, "composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        field.tap()
        field.typeText(Self.prompt)
        let send = element(app, "composer-send")
        XCTAssertTrue(send.waitForExistence(timeout: 5), file: file, line: line)
        send.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 20), "a create closes the palette", file: file, line: line)
    }

    /// The detail shows a session the fixture didn't have.
    private func assertNewSessionSelected(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 20), app.debugDescription, file: file, line: line)
        let isNew = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label IN %@) AND label != ''", Self.fixtureSessions), object: detail)
        XCTAssertEqual(XCTWaiter().wait(for: [isNew], timeout: 20), .completed, "selected: \(detail.label)", file: file, line: line)
    }

    /// iPhone: the list shows no selection (backing out of a session drops it), so the first ✎ asks for the project;
    /// the next one opens on the draft's last pick, rooted on the page.
    func testTheButtonAsksTheProjectFirstThenCreatesAndSelectsAndReopensOnTheLastPick() async throws {
        let app = try await launch()
        let button = element(app, "shell.newSession")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let pick = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-new-session-choose-project-' AND label BEGINSWITH 'demo'")).firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 10), app.debugDescription)
        pick.tap()
        XCTAssertTrue(element(app, "palette-new-session-project").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(element(app, "palette-new-session-project").label, "demo")
        create(app)
        assertNewSessionSelected(app)

        // Back to the list (compact), where the bottom bar is: ✎ reopens on the draft's last pick.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        XCTAssertTrue(element(app, "palette-new-session-project").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(element(app, "palette-new-session-project").label, "demo")
        XCTAssertTrue(element(app, "palette-close").exists, "rooted on the page: Close, no Back to an empty list")
    }

    func testAProjectHeadersPlusOpensNewSessionOnThatProject() async throws {
        let app = try await launch(projects: FixtureSpec.Group(name: "Work", projects: ["site"]))
        let plus = element(app, "new-session-site")
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "the header's + shows at rest on touch: \(app.debugDescription)")
        plus.tap()
        XCTAssertTrue(element(app, "palette-new-session-project").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(element(app, "palette-new-session-project").label, "site")
        XCTAssertFalse(element(app, "project-page").exists, "the + doesn't open the project page")
        create(app)
        assertNewSessionSelected(app)
    }

    /// Attachments in New Session (#909): the + menu's Files (the picker stood in by the launch seam) stages the file
    /// under the draft's pending agent before any session exists; Send creates the session with it on the first prompt.
    func testAFileAttachedInNewSessionIsOnTheCreatedSessionsFirstPrompt() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "ui-new-session-\(UUID().uuidString).png")
        let size = CGSize(width: 64, height: 48)
        try UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let app = try await launch(projects: FixtureSpec.Group(name: "Work", projects: ["site"]), attachFile: file)
        let plus = element(app, "new-session-site")
        XCTAssertTrue(plus.waitForExistence(timeout: 10), app.debugDescription)
        plus.tap()
        XCTAssertTrue(element(app, "palette-new-session-project").waitForExistence(timeout: 10), app.debugDescription)
        let add = element(app, "composer-add")
        XCTAssertTrue(add.waitForExistence(timeout: 10), "New Session's composer offers attachments: \(app.debugDescription)")
        add.tap()
        let files = element(app, "composer-add-files")
        XCTAssertTrue(files.waitForExistence(timeout: 5), app.debugDescription)
        files.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "attachment-1").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "palette-new-session-error").waitForNonExistence(timeout: 5), app.debugDescription)
        create(app)
        assertNewSessionSelected(app)
        let sent = app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "prompt-attachment-")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 20), "the first prompt shows no attachment: \(app.debugDescription)")
    }
}
