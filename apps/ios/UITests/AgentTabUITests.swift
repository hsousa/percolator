import XCTest

/// The agent tab (#982) against a fixture whose agent has run a recorded turn: the shared surface shows the
/// transcript, and is back after another tab was shown. The collection-view transcript (#984): it opens at the newest
/// row, loads earlier pages, jumps back to the latest, toggles a tool line and a tool group (#847), and hosts a pending question as its last row.
/// The composer field (#1075) sends a typed prompt, with an attachment from the `+` menu (#1076).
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
    /// The transcript runs behind the composer (#1105): only what lies above the field counts.
    private func isShown(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        var visible = transcript(app).frame
        // The transcript runs under the nav bar (#1262): what the glass covers isn't shown.
        let bar = app.navigationBars.firstMatch
        if bar.exists, bar.frame.maxY > visible.minY {
            visible = CGRect(x: visible.minX, y: bar.frame.maxY, width: visible.width, height: max(0, visible.maxY - bar.frame.maxY))
        }
        let field = self.element(app, "composer-field")
        if field.exists { visible.size.height = max(0, min(visible.maxY, field.frame.minY) - visible.minY) }
        return visible.contains(CGPoint(x: frame.midX, y: frame.midY))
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
    private func openAgent(_ turn: FakeTurn, attachFile: URL? = nil) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: turn))
        let app = launchApp(pairedWith: fixture, attachFile: attachFile)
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

    /// The transcript runs behind the glass composer (#1105): it reaches below the field's top, while the newest row
    /// rests above the bubble.
    func testTheTranscriptScrollsBehindTheComposer() async throws {
        let app = try await openAgent(.long)
        let end = transcriptText(app, containing: Self.longTurnEnd)
        XCTAssertTrue(end.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(waitShown(end, in: app), app.debugDescription)
        let field = element(app, "composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(transcript(app).frame.maxY, field.frame.minY, "the transcript reaches under the composer")
        XCTAssertLessThan(end.frame.maxY, field.frame.minY, "the newest row sits above the bubble")
    }

    /// Scrolled up, the Jump to latest pill shows; it scrolls back to the newest row and goes away.
    func testJumpToLatestReturnsToTheNewestRow() async throws {
        let app = try await openAgent(.long)
        let end = transcriptText(app, containing: Self.longTurnEnd)
        XCTAssertTrue(end.waitForExistence(timeout: 30), app.debugDescription)
        // Scrolling up loads the history (#1531), whose prompt folds the turn's work: folded, it fits one screen. Opened,
        // it is long again, with the view up at the prompt, far from the end.
        scrollUpToThePrompt(app)
        transcript(app).openTurnFolds()
        let pill = element(app, "jump-to-latest")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(isShown(end, in: app))
        press(pill)
        XCTAssertTrue(waitShown(end, in: app), app.debugDescription)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 10))
    }

    /// #1531: scrolling up through a snapshot cut to the budget loads the older pages by itself (never a press) until the
    /// prompt (the oldest) shows; each page lands above the viewport, so the rows in view stay put.
    func testScrollingUpBringsInTheOldestRows() async throws {
        let app = try await openAgent(.long)
        XCTAssertTrue(transcriptText(app, containing: Self.longTurnEnd).waitForExistence(timeout: 30), app.debugDescription)
        scrollUpToThePrompt(app)
        XCTAssertFalse(element(app, "load-earlier").exists)
    }

    /// Scrolls up until the `.long` turn's prompt (its oldest row, past the snapshot budget) is in: its turn fold, which
    /// holds the turn's work, exists from then on. Only rows near the viewport have cells: the prompt exists once
    /// scrolled to.
    private func scrollUpToThePrompt(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let prompt = transcriptText(app, containing: "Tell the phone a long story")
        for _ in 0 ..< 60 where !prompt.exists {
            transcript(app).swipeDown(velocity: .fast)
            _ = prompt.waitForExistence(timeout: 0.5)
        }
        XCTAssertTrue(prompt.exists, app.debugDescription, file: file, line: line)
    }

    /// A tap on a tool line's header expands it and a second collapses it (the drawn row's toggle region). On
    /// `.fileLinks`, whose one call (a `Read`) is a lone line: `.long`'s one call shares a group with its thought (#1508),
    /// so it has no tool line.
    func testATapTogglesAToolLine() async throws {
        let app = try await openAgent(.fileLinks)
        XCTAssertTrue(transcriptText(app, containing: "THE-END-MARKER").waitForExistence(timeout: 30), app.debugDescription)
        transcript(app).openTurnFolds()
        let tool = transcript(app).descendants(matching: .any).matching(identifier: "tool-line-toolu_read").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(tool.value as? String, "Collapsed")
        press(tool)
        XCTAssertTrue(tool.waitForValue("Expanded", timeout: 5), app.debugDescription)
        press(tool)
        XCTAssertTrue(tool.waitForValue("Collapsed", timeout: 5), app.debugDescription)
    }

    /// #847: a run of calls is one group row, expanding inline as on the Mac: a tap lists one entry per call, an entry
    /// opens to its call's body, and a second tap on the group closes it again.
    func testAToolGroupExpandsInlineToItsCallsAndACallToItsBody() async throws {
        let app = try await openAgent(.toolRun)
        XCTAssertTrue(transcriptText(app, containing: "Ran the checks").waitForExistence(timeout: 30), app.debugDescription)
        transcript(app).openTurnFolds()
        func any(_ id: String) -> XCUIElement { transcript(app).descendants(matching: .any)[id].firstMatch }
        let group = any("tool-group-toolu_g1")
        XCTAssertTrue(group.waitForExistence(timeout: 10), "five calls in a row are no group: \(app.debugDescription)")
        XCTAssertEqual(group.value as? String, "Collapsed")
        XCTAssertTrue(group.label.hasPrefix("Ran 3 commands"), group.label)
        XCTAssertFalse(any("tool-line-toolu_g1").exists, "a closed group shows no entries")
        // #1291: the Edit is a step of the run like the others.
        XCTAssertFalse(any("tool-line-toolu_g5").exists, "a closed group shows the Edit")

        press(group)
        XCTAssertTrue(group.waitForValue("Expanded", timeout: 5), app.debugDescription)
        let entry = any("tool-line-toolu_g1")
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "the open group lists no entries: \(app.debugDescription)")
        for call in 2...5 { XCTAssertTrue(any("tool-line-toolu_g\(call)").exists, "no entry for call \(call)") }
        XCTAssertEqual(entry.value as? String, "Collapsed")
        // The call's output (short: a text region, no Show more toggle `tool-output-<id>`).
        let output = transcriptText(app, containing: "Sources/Greeting.swift")
        XCTAssertFalse(output.exists, "a closed entry shows its output")

        press(entry)
        XCTAssertTrue(entry.waitForValue("Expanded", timeout: 5), app.debugDescription)
        XCTAssertTrue(output.waitForExistence(timeout: 5), "the entry opened to no body: \(app.debugDescription)")

        press(group)
        XCTAssertTrue(group.waitForValue("Collapsed", timeout: 5), app.debugDescription)
        XCTAssertTrue(entry.waitForNonExistence(timeout: 5), "a closed group still shows its entries")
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

    /// ⌘K inside a session (#1318): Change Permission Mode… lists the modes, and a pick reaches the agent.
    func testThePaletteChangesThePermissionMode() async throws {
        let app = try await openAgent(.text)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 30), app.debugDescription)
        let chip = element(app, "composer-settings")
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(chip.label.contains("Plan"), chip.label)
        app.typeKey("k", modifierFlags: .command)
        let field = element(app, "palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("permission")
        let row = element(app, "palette-row-this-session:agent-mode")
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let plan = element(app, "palette-row-this-session:agent-mode:plan")
        XCTAssertTrue(plan.waitForExistence(timeout: 10), app.debugDescription)
        plan.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 10), app.debugDescription)
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Plan"), object: chip)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 30), .completed, app.debugDescription)
    }

    /// The `+` menu's Files (#1076; the picker stood in by the launch seam) puts a tile in the strip and its token in the
    /// field; a tap on the tile opens Quick Look; Send sends the prompt with it and the transcript shows its tile.
    func testTheComposerSendsAPromptWithAnAttachment() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "ui-attachment-\(UUID().uuidString).png")
        let size = CGSize(width: 64, height: 48)
        try UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let app = try await openAgent(.text, attachFile: file)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 30), app.debugDescription)
        let add = element(app, "composer-add")
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        add.tap()
        let files = element(app, "composer-add-files")
        XCTAssertTrue(files.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "composer-add-photos").exists, app.debugDescription)
        press(files)
        let tile = element(app, "attachment-1")
        XCTAssertTrue(tile.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "attachment-remove-1").exists, app.debugDescription)
        let field = element(app, "composer-field")
        XCTAssertTrue(field.waitForValue("[Image #1]", timeout: 5), "\(field.value ?? "nil")")
        tile.tap()
        closeQuickLook(app)
        let send = element(app, "composer-send")
        XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
        send.tap()
        let sent = transcript(app).descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "prompt-attachment-")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(tile.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(field.waitForValue("", timeout: 5), "\(field.value ?? "nil")")
        // The drawn transcript's tile opens it too.
        press(sent)
        closeQuickLook(app)
    }

    /// Waits for the preview's picture, then closes it. A tap before it has loaded is dropped, and once loaded its chrome
    /// may be hidden: a tap on the picture shows it again.
    private func closeQuickLook(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let picture = element(app, "QLMarkupImageItemViewControllerMarkupImageViewAccessibilityIdentifier")
        XCTAssertTrue(picture.waitForExistence(timeout: 20), app.debugDescription, file: file, line: line)
        let done = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].firstMatch
        if !done.waitForExistence(timeout: 3) { picture.tap() }
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        done.tap()
        XCTAssertTrue(picture.waitForNonExistence(timeout: 10), app.debugDescription, file: file, line: line)
    }

    /// One surface kept across sessions (ADR 0016, #796): text typed in A's composer stays with A, B's composer is B's own.
    /// Typed at compact width (under the forced split the detail's toolbars take its taps), then read at regular width,
    /// where one workspace and agent surface serve both sessions (the list beside the detail).
    func testTextTypedInOneSessionsComposerStaysWithIt() async throws {
        let fixture = try await startFixture(FixtureSpec(
            project: "demo", sessions: ["demo", "other"], fakeClaudeTurn: .text, turnInEverySession: true))
        let app = launchApp(pairedWith: fixture)
        let rowA = element(app, "session-row-demo")
        XCTAssertTrue(rowA.waitForExistence(timeout: 30), app.debugDescription)
        let field = element(app, "composer-field")

        rowA.tap()
        XCTAssertTrue(shows(app, session: "demo"), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "phone in demo").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("Only for demo")
        XCTAssertTrue(field.waitForValue("Only for demo", timeout: 5), "\(field.value ?? "nil")")

        app.buttons["debug.sizeClass"].tap()
        let rowB = element(app, "session-row-other")
        XCTAssertTrue(rowB.waitForExistence(timeout: 10), "the list didn't show beside the detail")
        XCTAssertTrue(field.waitForValue("Only for demo", timeout: 5), "regular width lost demo's text: \(field.value ?? "nil")")

        rowB.tap()
        XCTAssertTrue(shows(app, session: "other"), app.debugDescription)
        // The kept transcript retargeted: other's own prompt, not demo's.
        XCTAssertTrue(transcriptText(app, containing: "phone in other").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(transcriptText(app, containing: "phone in demo").exists, "demo's rows still show")
        XCTAssertTrue(field.waitForValue("", timeout: 5), "other's composer shows \(field.value ?? "nil")")

        rowA.tap()
        XCTAssertTrue(shows(app, session: "demo"), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "phone in demo").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(field.waitForValue("Only for demo", timeout: 5), "demo's composer shows \(field.value ?? "nil")")
    }

    /// The detail shows `session` (`session.detail`'s label is its name).
    private func shows(_ app: XCUIApplication, session: String) -> Bool {
        app.descendants(matching: .any).matching(identifier: "session.detail")
            .matching(NSPredicate(format: "label == %@", session)).firstMatch.waitForExistence(timeout: 10)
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

        // Files (opened where the layout puts it, shown at compact), then back to the agent: its lease is taken again.
        openTabsMenu(app)
        openNewTab(app, "Files")
        XCTAssertTrue(element(app, "workspace.placeholder").waitForExistence(timeout: 10))
        openTabsMenu(app)
        let agent = tabsMenuItem(app, "Claude")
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
