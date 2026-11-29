import XCTest

/// The agent tab (#982) against a fixture whose agent has run a recorded turn: the shared surface shows the
/// transcript, and is back after another tab was shown. The collection-view transcript (#984): it opens at the newest
/// row, loads earlier pages, jumps back to the latest, toggles a tool line, and hosts a pending question as its last row.
/// The composer field (#1075) sends a typed prompt.
final class AgentTabUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func transcriptText(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private typealias FakeTurn = FixtureSpec.FakeTurn

    /// In the transcript's viewport. Drawn rows' elements aren't `isHittable` to XCUITest (its accessibility hit test
    /// doesn't reach a collection view cell's custom elements: #643 E), so on screen is read from frames and taps go to
    /// coordinates, the touch a person makes.
    private func isShown(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return transcript(app).frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func waitShown(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isShown(element, in: app) {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return true
    }

    private func press(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func transcript(_ app: XCUIApplication) -> XCUIElement { app.collectionViews["transcript"].firstMatch }

    /// The fixture's root agent on screen.
    private func openAgent(_ turn: FakeTurn) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: turn))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    /// The long turn's closing text, its newest row (drawn with typographic quotes: no apostrophe here).
    private static let longTurnEnd = "so I couldn"

    /// Opens at the newest row (followed), not the oldest.
    func testALongTranscriptOpensAtItsNewestRow() async throws {
        let app = try await openAgent(.long)
        let end = transcriptText(app, containing: Self.longTurnEnd)
        XCTAssertTrue(end.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(waitShown(end, in: app), app.debugDescription)
        XCTAssertFalse(isShown(transcriptText(app, containing: "Paragraph 1."), in: app))
        XCTAssertFalse(element(app, "jump-to-latest").exists)
    }

    /// Scrolled up, the Jump to latest pill shows; it scrolls back to the newest row and goes away.
    func testJumpToLatestReturnsToTheNewestRow() async throws {
        let app = try await openAgent(.long)
        let end = transcriptText(app, containing: Self.longTurnEnd)
        XCTAssertTrue(end.waitForExistence(timeout: 30), app.debugDescription)
        transcript(app).swipeDown(velocity: .fast)
        transcript(app).swipeDown(velocity: .fast)
        let pill = element(app, "jump-to-latest")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(isShown(end, in: app))
        press(pill)
        XCTAssertTrue(waitShown(end, in: app), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 10))
    }

    /// At the top of a snapshot cut to the budget, Load earlier pages in older rows until the prompt (the oldest) shows.
    func testLoadEarlierBringsInTheOldestRows() async throws {
        let app = try await openAgent(.long)
        XCTAssertTrue(transcriptText(app, containing: Self.longTurnEnd).waitForExistence(timeout: 30), app.debugDescription)
        let loadEarlier = element(app, "load-earlier")
        for _ in 0 ..< 30 where !isShown(loadEarlier, in: app) { transcript(app).swipeDown(velocity: .fast) }
        XCTAssertTrue(isShown(loadEarlier, in: app), app.debugDescription)
        let prompt = transcriptText(app, containing: "Tell the phone a long story")
        // A page lands above the viewport (the rows in view stay put): scroll up again to the next Load earlier, and on
        // to the prompt once the daemon has nothing older (only rows near the viewport have cells).
        for _ in 0 ..< 40 where !prompt.exists {
            if isShown(loadEarlier, in: app) {
                press(loadEarlier)
                _ = prompt.waitForExistence(timeout: 2)
            } else {
                transcript(app).swipeDown(velocity: .fast)
            }
        }
        XCTAssertTrue(prompt.exists, app.debugDescription)
        XCTAssertFalse(loadEarlier.exists)
    }

    /// A tap on a tool line's header expands it and a second collapses it (the drawn row's toggle region).
    func testATapTogglesAToolLine() async throws {
        let app = try await openAgent(.long)
        XCTAssertTrue(transcriptText(app, containing: Self.longTurnEnd).waitForExistence(timeout: 30), app.debugDescription)
        let tool = transcript(app).descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "tool-line-")).firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(tool.value as? String, "Collapsed")
        press(tool)
        XCTAssertTrue(tool.waitForValue("Expanded", timeout: 5), app.debugDescription)
        press(tool)
        XCTAssertTrue(tool.waitForValue("Collapsed", timeout: 5), app.debugDescription)
    }

    /// The pending question is the transcript's last row (below the prompt, inside the transcript, nothing pinned over the
    /// composer); Submit answers it, the card goes and the reply streams in below (followed).
    func testAPendingQuestionIsTheLastRowAndSubmitAnswersIt() async throws {
        let app = try await openAgent(.question)
        let card = transcript(app).descendants(matching: .any)["question-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), app.debugDescription)
        let prompt = transcriptText(app, containing: "Ask the phone a question")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThanOrEqual(card.frame.minY, prompt.frame.maxY)
        let option = element(app, "question-option-0-0")
        XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
        press(option)
        press(element(app, "question-submit"))
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), app.debugDescription)
        let reply = transcriptText(app, containing: "Keep the spacing tight")
        XCTAssertTrue(waitShown(reply, in: app, timeout: 20), app.debugDescription)
    }

    /// The composer field (#1075): typing enables Send, Send puts the prompt in the transcript and empties the field; while
    /// the turn runs (the fake replays nothing more) Stop shows beside it.
    func testTheComposerSendsATypedPrompt() async throws {
        let app = try await openAgent(.text)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 30), app.debugDescription)
        let field = element(app, "composer-field")
        let send = element(app, "composer-send")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled, "dimmed while there is nothing to send")
        field.tap()
        field.typeText("Ping from the phone")
        XCTAssertTrue(field.waitForValue("Ping from the phone", timeout: 5), "\(field.value ?? "nil")")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(transcriptText(app, containing: "Ping from the phone").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(field.waitForValue("", timeout: 5), "\(field.value ?? "nil")")
        XCTAssertTrue(element(app, "composer-interrupt").waitForExistence(timeout: 10), app.debugDescription)
    }

    /// The settings sheet (#1077): Permissions pushes its list, a pick pops back and applies, and the chip names the
    /// non-default mode once the fake `claude` has accepted it.
    func testTheSettingsSheetChangesThePermissionMode() async throws {
        let app = try await openAgent(.text)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 30), app.debugDescription)
        let chip = element(app, "composer-settings")
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(chip.label.contains("Plan"), chip.label)
        chip.tap()
        let permissions = element(app, "status-mode")
        XCTAssertTrue(permissions.waitForExistence(timeout: 10), app.debugDescription)
        permissions.tap()
        let plan = element(app, "status-mode-plan")
        XCTAssertTrue(plan.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(plan.isSelected)
        plan.tap()
        XCTAssertTrue(plan.waitForNonExistence(timeout: 10), "popped back")
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ AND enabled == true", "Plan"), object: permissions)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 30), .completed, app.debugDescription)
        permissions.tap()
        XCTAssertTrue(plan.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(plan.isSelected)
        app.navigationBars.buttons.firstMatch.tap()
        let close = element(app, "composer-settings-close")
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        close.tap()
        XCTAssertTrue(permissions.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(chip.label.contains("Plan"), chip.label)
    }

    func testTheTranscriptShowsTheTurnAndIsBackAfterAnotherTab() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()

        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "Say hello to the phone").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 10), app.debugDescription)

        // Files (opened in Side, shown at compact), then back to the agent: its lease is taken again.
        element(app, "workspace.tabs").tap()
        element(app, "workspace.newTab").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        element(app, "workspace.newTab.kind.files").tap()
        XCTAssertTrue(element(app, "workspace.placeholder").waitForExistence(timeout: 10))
        element(app, "workspace.tabs").tap()
        let agent = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-tab-agent:")).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        agent.tap()
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 10), app.debugDescription)
    }
}

private extension XCUIElement {
    func waitForValue(_ value: String, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
