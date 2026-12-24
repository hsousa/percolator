import XCTest

/// The session workspace (#435) against a fixture daemon: the title menu (#1262, trimmed in #1284) names the pane shown
/// and lists the open tabs without area names, New Tab (the palette) opens a tab where the layout's rule puts it, the agent and
/// terminal tabs show their surface and the others their placeholder, and a tab closes through the daemon. A local split (#1263) starts from ◫
/// and closes from a half's Show Alone, leaving the daemon layout as it was. No captions: the transcript runs under the
/// nav bar.
final class SessionWorkspaceUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired with a fixture, the `feature` session opened (a turn in it: its transcript has rows).
    private func openFeature() async throws -> XCUIApplication {
        try await openFeatureOfFixture().app
    }

    private func openFeatureOfFixture() async throws -> (app: XCUIApplication, fixture: Fixture) {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"], fakeClaudeTurn: .text, turnInEverySession: true))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        return (app, fixture)
    }

    /// The transcript starts above the title menu's bottom edge: it runs under the nav bar.
    private func assertTranscriptRunsUnderTheBar(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let transcript = element(app, "transcript")
        XCTAssertTrue(transcript.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let title = element(app, "workspace.tabs")
        XCTAssertLessThan(transcript.frame.minY, title.frame.maxY, "the transcript stops under the bar", file: file, line: line)
    }

    func testTheAgentTabShowsItsSurfaceAndTheMenuNamesNoArea() async throws {
        let app = try await openFeature()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "workspace.placeholder").exists)
        assertTranscriptRunsUnderTheBar(app)

        // The title names the agent's pane; its menu lists the tabs flat, no area, Move or Full Screen (#1284).
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Tabs, Claude"), element(app, "workspace.tabs").label)
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Claude").exists, app.debugDescription)
        XCTAssertFalse(app.collectionViews.staticTexts["Main"].exists, app.debugDescription)
        XCTAssertFalse(tabsMenuItem(app, "Move Tab").exists)
        XCTAssertFalse(tabsMenuItem(app, "Full Screen").exists, "the agent's pane has no full screen")
        XCTAssertFalse(tabsMenuItem(app, "Split With").exists)
    }

    func testNewTabOpensFilesShowsItAndClosesIt() async throws {
        let app = try await openFeature()
        openTabsMenu(app)
        openNewTab(app, "Files")

        // The daemon's layout now has Files (in Side, its kind's area), shown here and named by the title.
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"), placeholder.label)
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Files"), element(app, "workspace.tabs").label)
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Files").exists, app.debugDescription)
        XCTAssertFalse(app.collectionViews.staticTexts["Side"].exists, app.debugDescription)
        // A portrait iPhone has no room for two panes: no ◫ (#1263).
        XCTAssertFalse(element(app, "workspace.split.toggle").exists)

        // New Tab is the palette's Open… (#1428): Terminal opens and the pane shows it.
        openNewTab(app, "Terminal")
        XCTAssertTrue(element(app, "terminal-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))

        // Tap a row: the agent's pane shows again.
        openTabsMenu(app)
        tabsMenuItem(app, "Claude").tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))

        // An agent's tab closes its agent (ADR 0056), and says so.
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Close Agent").exists)
        XCTAssertFalse(tabsMenuItem(app, "Close Tab").exists)
        // Show Files, then close it from the menu: it leaves the menu.
        tabsMenuItem(app, "Files").tap()
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        openTabsMenu(app)
        tabsMenuItem(app, "Close Tab").tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Claude").exists)
        XCTAssertFalse(tabsMenuItem(app, "Files").exists)
    }

    /// #1454: New Tab ▸ New Agent adds a second agent whose tab shows at once; both close, the last one too, and the empty
    /// session offers New Agent.
    func testNewAgentOpensItsOwnTabAndEveryAgentCloses() async throws {
        let app = try await openFeature()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        openTabsMenu(app)
        tabsMenuItem(app, "New Tab").tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'palette-row-open:' AND identifier ENDSWITH ':agent'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        app.typeText("New Agent\n")
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), app.debugDescription)
        let sheet = element(app, "palette")
        let field = sheet.descendants(matching: .any)["composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("Tidy the changelog")
        sheet.descendants(matching: .any)["composer-send"].firstMatch.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 20), "a create closes the palette")

        // Named from its prompt now that there are two, and shown.
        let title = element(app, "workspace.tabs")
        XCTAssertTrue(waitForLabel(title, containing: "Tidy the changelog"), title.label)
        let working = NSPredicate(format: "label CONTAINS 'Working'")
        let rested = XCTNSPredicateExpectation(predicate: NSCompoundPredicate(notPredicateWithSubpredicate: working), object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [rested], timeout: 20), .completed, title.label)

        openTabsMenu(app)
        tabsMenuItem(app, "Close Agent").tap()
        XCTAssertTrue(waitForLabel(title, containing: "Tabs, Claude"), title.label)
        openTabsMenu(app)
        tabsMenuItem(app, "Close Agent").tap()
        let newAgent = element(app, "workspace.empty.newAgent")
        XCTAssertTrue(newAgent.waitForExistence(timeout: 10), app.debugDescription)
        newAgent.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
    }

    /// #1263, #1284: in landscape (room for two panes, below 900 pt: no split by default) ◫ pairs Files beside the agent,
    /// each half titled in its half of the bar (the right title at the divider); both halves offer Swap Sides and Show
    /// Alone (no Close Split); the right half's Show Alone keeps it. The daemon's layout (the Mac's columns) never
    /// changes. Drag and fling: manual.
    func testASplitStartsFromTheToggleAndClosesLeavingTheDaemonLayout() async throws {
        let (app, fixture) = try await openFeatureOfFixture()
        let feature = try XCTUnwrap(fixture.sessions.first { $0.name == "feature" })
        openTabsMenu(app)
        openNewTab(app, "Files")
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"))
        openTabsMenu(app)
        tabsMenuItem(app, "Claude").tap()
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 10))
        let before = try await harness.layoutChrome(fixture, session: feature.id)

        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let right = element(app, "workspace.split.right")
        XCTAssertFalse(right.waitForExistence(timeout: 2), "a split by default below 900 pt")
        let toggle = element(app, "workspace.split.toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "◫ shows wherever a split fits: \(app.debugDescription)")
        toggle.tap()

        XCTAssertTrue(right.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitForLabel(right.descendants(matching: .any)["workspace.placeholder"], containing: "Files tabs"))
        XCTAssertTrue(element(app, "agent-surface").exists)
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Left Tabs, Claude"), element(app, "workspace.tabs").label)
        let rightTitle = element(app, "workspace.tabs.right")
        XCTAssertEqual(rightTitle.label, "Right Tabs, Files")
        // The right half's title starts at the divider.
        let divider = element(app, "workspace.split.divider")
        XCTAssertTrue(divider.exists, app.debugDescription)
        XCTAssertGreaterThanOrEqual(rightTitle.frame.minX, divider.frame.minX, "\(rightTitle.frame) \(divider.frame)")
        XCTAssertLessThan(rightTitle.frame.minX - divider.frame.maxX, 60, "\(rightTitle.frame) \(divider.frame)")
        let split = try await harness.layoutChrome(fixture, session: feature.id)
        XCTAssertEqual(split, before, "the split changed the daemon's layout")

        // The right half: Swap Sides and Show Alone, no Close Split. Swap: Files goes left.
        rightTitle.tap()
        XCTAssertTrue(tabsMenuItem(app, "Swap Sides").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(tabsMenuItem(app, "Show Alone").exists)
        XCTAssertFalse(tabsMenuItem(app, "Close Split").exists)
        tabsMenuItem(app, "Swap Sides").tap()
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Files"), element(app, "workspace.tabs").label)
        XCTAssertTrue(waitForLabel(rightTitle, containing: "Claude"), rightTitle.label)

        // The left half has Show Alone too: it keeps the left tab (Files).
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(tabsMenuItem(app, "Show Alone").waitForExistence(timeout: 5), app.debugDescription)
        tabsMenuItem(app, "Show Alone").tap()
        XCTAssertTrue(right.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Tabs, Files"), element(app, "workspace.tabs").label)
        let closed = try await harness.layoutChrome(fixture, session: feature.id)
        XCTAssertEqual(closed, before, "closing the split changed the daemon's layout")
    }

    /// A terminal tab (#443) draws the daemon's shell (the fixture's echoes lines back after `READY`), takes typed keys and,
    /// over the software keyboard, the modifier bar's: `|` from the bar reaches the shell like a typed one.
    func testATerminalTabShowsTheShellAndTakesKeysFromTheKeyboardAndTheBar() async throws {
        let app = try await openFeature()
        openTabsMenu(app)
        openNewTab(app, "Terminal")
        let surface = element(app, "terminal-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitForValue(surface, containing: "READY"), String(describing: surface.value))

        surface.tap()
        surface.typeText("hello\n")
        XCTAssertTrue(waitForValue(surface, containing: "hello"), String(describing: surface.value))

        // The bar rides the software keyboard; none shows with a hardware keyboard (the simulator may have one).
        if softwareKeyboardShows(app) {
            let pipe = element(app, "terminal-key-|")
            XCTAssertTrue(pipe.waitForExistence(timeout: 5), "a software keyboard without the bar: \(app.debugDescription)")
            XCTAssertTrue(element(app, "terminal-key-esc").exists && element(app, "terminal-key-ctrl").exists)
            pipe.tap()
            surface.typeText("\n")
            XCTAssertTrue(waitForValue(surface, containing: "|"), String(describing: surface.value))
        }
    }

    /// #1394: the pane's title and the menu's row name the program a terminal runs.
    func testATerminalsTitleAndMenuRowNameItsProgram() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], fakeClaudeTurn: .text, terminalProgram: "nvim"))
        let app = launchApp(pairedWith: fixture)
        let session = element(app, "session-row-demo")
        XCTAssertTrue(session.waitForExistence(timeout: 30), app.debugDescription)
        session.tap()
        openTabsMenu(app)
        openNewTab(app, "Terminal")
        let title = element(app, "workspace.tabs")
        XCTAssertTrue(waitForLabel(title, containing: ", running nvim"), title.label)

        // Off screen, its row draws the icon in place of the checkmark: kept in the result for a look.
        openTabsMenu(app)
        tabsMenuItem(app, "Claude").tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        openTabsMenu(app)
        let row = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS ', running nvim'")).firstMatch
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "program-menu-row"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(row.exists, app.debugDescription)
    }

    /// Whether the software keyboard comes on screen. With a hardware keyboard it can exist parked below the screen (#1575),
    /// so its existence alone says nothing.
    private func softwareKeyboardShows(_ app: XCUIApplication) -> Bool {
        let keyboard = app.keyboards.firstMatch
        let window = app.windows.firstMatch
        let onScreen = NSPredicate { _, _ in
            guard keyboard.exists else { return false }
            let shown = keyboard.frame.intersection(window.frame)
            return !shown.isNull && shown.height > 0
        }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: onScreen, object: nil)], timeout: 5) == .completed
    }

    private func waitForValue(_ element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }
}
