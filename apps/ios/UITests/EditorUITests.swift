import XCTest

/// The iOS editor (#1173) against a fixture daemon: a file's preview tab edits it in place, and what is typed reaches the
/// daemon, which saves it to the Mac's disk.
final class EditorUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testTypingInAPreviewTabReachesTheMac() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))

        // The file's preview tab, opened on the Mac (an iPhone's palette shows only from the sessions list), then shown
        // from the tabs popover.
        try await harness.openPreview(fixture, session: fixture.sessions[0].id, path: "README.md")
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5))
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-tab-preview:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 15), app.debugDescription)
        tab.tap()

        // README.md is Markdown: rendered first, the editor behind Source (which takes the caret).
        let source = element(app, "preview-source-toggle")
        XCTAssertTrue(source.waitForExistence(timeout: 20), app.debugDescription)
        source.tap()
        let editor = app.textViews["preview-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(element(app, "preview-status-strip").exists)
        let initial = try await harness.readFile(fixture, project: "demo", path: "README.md")
        XCTAssertEqual(initial, "# demo\n")
        editor.tap()
        // The keyboard accessory shows with the keyboard.
        XCTAssertTrue(element(app, "editor-undo").waitForExistence(timeout: 10), app.debugDescription)
        editor.typeText("typed on the phone")

        // Autosave: the daemon's 1 s debounce, then the write.
        var text = initial
        for _ in 0 ..< 40 where !text.contains("typed on the phone") {
            try await Task.sleep(for: .milliseconds(250))
            text = try await harness.readFile(fixture, project: "demo", path: "README.md")
        }
        XCTAssertTrue(text.contains("typed on the phone"), text)
        XCTAssertEqual(text.count, initial.count + "typed on the phone".count, "one insertion, nothing doubled: \(text)")
    }
}
