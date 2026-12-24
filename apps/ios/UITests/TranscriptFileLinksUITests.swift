import XCTest

/// Transcript file links, inline images and the picture viewer on iOS (#479, the Mac's #477) against `.fileLinks`: a
/// file link opens the file's preview tab (Share in its toolbar, no Save…); the inline image opens the viewer (Share,
/// Open in Tab), whose Open in Tab opens the picture's preview; a tool result's picture opens the viewer too.
/// Drawn rows are never hittable to XCUITest (#643 E): the link is touched at a coordinate in the reply's text region.
final class TranscriptFileLinksUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func transcript(_ app: XCUIApplication) -> XCUIElement {
        app.collectionViews["transcript"].firstMatch
    }

    private func reply(_ app: XCUIApplication) -> XCUIElement {
        transcript(app).descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Read the spec'")).firstMatch
    }

    /// The shown preview tab names `name` (its toolbar's `preview-name`).
    private func expectPreview(_ app: XCUIApplication, named name: String, _ message: String, line: UInt = #line) {
        let predicate = NSPredicate(format: "label == %@ OR value == %@", name, name)
        let shown = app.descendants(matching: .any).matching(identifier: "preview-name").matching(predicate).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 20), "\(message): \(app.debugDescription)", line: line)
    }

    /// Back to the agent's tab from the title menu (compact shows one tab).
    private func showAgent(_ app: XCUIApplication) {
        openTabsMenu(app)
        let tab = tabsMenuItem(app, "Claude")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), app.debugDescription)
        tab.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        // The menu's dismissal still covers the window for a moment: nothing under it takes a tap until it is gone.
        XCTAssertTrue(tabsMenuItem(app, "New Tab").waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testFileLinksOpenPreviewsAndPicturesOpenTheViewer() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .fileLinks))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply(app).waitForExistence(timeout: 20), "no reply: \(app.debugDescription)")

        // The inline image: a thumbnail read through the daemon, a button once loaded.
        let thumbnail = transcript(app).descendants(matching: .any).matching(identifier: "inline-image-shot.png").firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 20), "the inline image never loaded: \(app.debugDescription)")
        XCTAssertFalse(element(app, "inline-image-unavailable").exists)

        // "the spec" (after "Read ") links to docs/spec.md: its preview tab, with Share and no Save….
        reply(app).coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 60, dy: 0)).tap()
        expectPreview(app, named: "spec.md", "the spec link didn't open its preview")
        let share = element(app, "preview-share")
        XCTAssertTrue(share.waitForExistence(timeout: 10), "no Share in the preview's toolbar")
        XCTAssertTrue(share.isEnabled)
        XCTAssertFalse(element(app, "preview-save").exists, "iOS shares, never saves")
        XCTAssertFalse(element(app, "preview-open-default").exists)

        // The image opens the viewer: Copy, Share, Open in Tab; Open in Tab closes it and opens the picture's preview.
        showAgent(app)
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        XCTAssertTrue(thumbnail.isHittable, app.debugDescription)
        thumbnail.tap()
        let viewer = element(app, "image-viewer")
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the viewer didn't open: \(app.debugDescription)")
        XCTAssertTrue(element(app, "preview-image").waitForExistence(timeout: 10), "the viewer shows no picture")
        let viewerShare = element(app, "image-viewer-share")
        XCTAssertTrue(viewerShare.waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "image-viewer-save").exists, "iOS shares, never saves")
        let open = element(app, "image-viewer-open-sidebar")
        XCTAssertEqual(open.label, "Open in Tab")
        open.tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 10), "Open in Tab left the viewer open")
        expectPreview(app, named: "shot.png", "Open in Tab didn't open the picture's preview")

        // A tool result's picture (the Read's, once its row is expanded) opens the viewer too; Done closes it.
        showAgent(app)
        transcript(app).openTurnFolds()
        let tool = transcript(app).descendants(matching: .any).matching(identifier: "tool-line-toolu_read").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10), app.debugDescription)
        let toolPicture = transcript(app).descendants(matching: .any).matching(identifier: "tool-picture-toolu_read-0").firstMatch
        if !toolPicture.exists { tool.tap() }
        XCTAssertTrue(toolPicture.waitForExistence(timeout: 10), "the tool row shows no picture: \(app.debugDescription)")
        toolPicture.tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the tool picture didn't open the viewer")
        XCTAssertTrue(element(app, "image-viewer-open-sidebar").exists, "a Read of a file offers Open in Tab")
        element(app, "image-viewer-close").tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 10), "Done didn't close the viewer")
    }
}
