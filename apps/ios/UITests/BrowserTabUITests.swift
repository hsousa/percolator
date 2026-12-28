import XCTest

/// The browser tab on iOS (#444) against a fixture daemon: New Tab ▸ Browser opens a blank tab as the remote viewer
/// (no placeholder) with its bottom capsule (#1265: expanded and focused, collapsing, every action under ⋯), which
/// closes it. The fixture's daemon has no browser host sending
/// frames, so the page video, touch and keys over it are covered by `BrowserTouchInputTests`, `BrowserTouchKeyboardTests`
/// and a manual check.
final class BrowserTabUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testANewBrowserTabShowsTheRemoteViewerAndClosesFromItsMenu() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))

        // New Tab ▸ Browser: a blank tab.
        openTabsMenu(app)
        openNewTab(app, "Browser")
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(element(app, "workspace.placeholder").exists, "a browser tab is no placeholder on iOS")

        // The bottom capsule (#1265), expanded for a new tab with the address field focused: no history yet.
        let field = element(app, "browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        let focused = NSPredicate { _, _ in (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: focused, evaluatedWith: nil)], timeout: 5), .completed,
                       "a new tab focuses the address field")
        let back = element(app, "browser-back")
        XCTAssertFalse(back.isEnabled, "a new tab has no history")
        for id in ["browser-forward", "browser-reload", "browser-menu"] {
            XCTAssertTrue(element(app, id).exists, id)
        }
        // The pane's half of the nav bar keeps only its title menu.
        XCTAssertTrue(element(app, "workspace.tabs").exists)
        // The page area says what it is doing: connecting, ended (no browser host here) or the blank tab's servers.
        let pageStates = ["browser-remote-connecting", "browser-remote-ended", "browser-empty-state"]
        let shown = NSPredicate { _, _ in pageStates.contains { self.element(app, $0).exists } }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: shown, evaluatedWith: nil)], timeout: 20), .completed,
                       app.debugDescription)

        // ⋯ > Type on Page: the address row stays (one tap on the field edits it), the field lets go.
        element(app, "browser-menu").tap()
        let typeOnPage = tabsMenuItem(app, "Type on Page")
        XCTAssertTrue(typeOnPage.waitForExistence(timeout: 5), app.debugDescription)
        typeOnPage.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "always the address row: \(app.debugDescription)")
        XCTAssertFalse(element(app, "browser-host-chip").exists)
        XCTAssertNotEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true, "the page took the keyboard")
        // One tap on the address edits it (the page's keyboard goes).
        field.tap()
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: focused, evaluatedWith: nil)], timeout: 5), .completed,
                       "one tap focuses the address field")

        // ⋯ > Dev Servers… shows its popover (presented as the menu closes).
        element(app, "browser-menu").tap()
        let servers = tabsMenuItem(app, "Dev Servers…")
        XCTAssertTrue(servers.waitForExistence(timeout: 5), app.debugDescription)
        servers.tap()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 30), app.debugDescription)
        app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        XCTAssertTrue(popover.waitForNonExistence(timeout: 30), app.debugDescription)

        // ⋯ holds every other action.
        element(app, "browser-menu").tap()
        let notes = tabsMenuItem(app, "Add Notes to Page")
        XCTAssertTrue(notes.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(notes.isEnabled, "a blank tab has nothing to note")
        for title in ["Type on Page", "Dev Servers…", "Copy URL", "Open in Safari", "Close Tab"] {
            XCTAssertTrue(tabsMenuItem(app, title).waitForExistence(timeout: 5), "\(title): \(app.debugDescription)")
        }
        XCTAssertTrue(app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Clear'")).firstMatch.exists,
                      app.debugDescription)

        // ⋯ > Close Tab: the tab leaves the layout.
        tabsMenuItem(app, "Close Tab").tap()
        XCTAssertTrue(element(app, "browser-surface").waitForNonExistence(timeout: 10), app.debugDescription)
    }

    /// Full Screen (#1266) from the title menu: the page alone, no nav bar or capsule; the pill (Back, Reload, the
    /// address, Exit) shows on entry; Exit leaves it with the capsule back.
    func testFullScreenEntersFromTheTitleMenuAndExitsByID() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        openTabsMenu(app)
        openNewTab(app, "Browser")
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)

        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        let cover = element(app, "workspace.fullScreen")
        XCTAssertTrue(cover.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.navigationBars.firstMatch.isHittable, "no nav bar over the page")
        XCTAssertFalse(element(app, "browser-url-field").exists, "the capsule stays in the pane")
        for id in ["browser-fullscreen-back", "browser-fullscreen-reload", "browser-fullscreen-url-field"] {
            XCTAssertTrue(element(app, id).exists, "\(id) in the pill: \(app.debugDescription)")
        }
        let exit = element(app, "workspace.fullScreen.exit")
        XCTAssertTrue(exit.exists)
        exit.tap()

        XCTAssertTrue(cover.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "workspace.tabs").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "browser-surface").exists)
        XCTAssertTrue(element(app, "browser-capsule").waitForExistence(timeout: 5)
                      || element(app, "browser-url-field").exists, app.debugDescription)
    }

    /// Notes mode (#1647): its bar takes the address bar's place and gives it back, the message stays, and full screen has
    /// none. Picking an element needs a page: `BrowserNotesModelTests`, `BrowserTouchInputTests` and a manual check.
    func testNotesModeTakesTheAddressBarsPlaceAndKeepsItsMessage() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let session = try XCTUnwrap(fixture.sessions.first { $0.name == "feature" })
        try await harness.openBrowser(fixture, session: session.id, url: "https://a.test/")
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        if !element(app, "browser-surface").waitForExistence(timeout: 5) {
            openTabsMenu(app)
            app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'a.test'")).firstMatch.tap()
        }
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)

        openNotes(app)
        let message = element(app, "browser-notes-message")
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "browser-notes-hint").exists)
        XCTAssertFalse(element(app, "browser-url-field").exists, "the notes bar takes its place")
        XCTAssertFalse(element(app, "browser-notes-send").isEnabled, "no notes yet")
        message.tap()
        app.typeText("All of it")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)

        element(app, "browser-notes-close").tap()
        XCTAssertTrue(element(app, "browser-menu").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(message.exists)
        openNotes(app)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.value as? String, "All of it", "the message stays")

        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        XCTAssertTrue(element(app, "workspace.fullScreen").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(message.exists, "no notes in full screen")
        element(app, "workspace.fullScreen.exit").tap()
        XCTAssertTrue(message.waitForExistence(timeout: 10), "as it was: \(app.debugDescription)")
    }

    private func openNotes(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "browser-menu").waitForExistence(timeout: 10), app.debugDescription)
        element(app, "browser-menu").tap()
        let notes = tabsMenuItem(app, "Add Notes to Page")
        XCTAssertTrue(notes.waitForExistence(timeout: 5), app.debugDescription)
        notes.tap()
    }
}
