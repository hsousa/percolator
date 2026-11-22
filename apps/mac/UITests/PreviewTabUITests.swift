import PercolatorClient
import PercolatorProtocol
import XCTest

/// File preview tabs (#476, ADR 0004): a `preview.open` shows the file rendered in a side tab that follows its changes,
/// then the tab closes.
final class PreviewTabUITests: PercolatorUITestCase {
    /// Opens `path` in `session` as another client would (links and agents come later), returning the tab.
    private func openPreview(_ path: String, in session: SessionID) async throws -> PreviewTab {
        let (client, _) = try await daemon.connect()
        let answer = try await client.request(.previewOpen(PreviewOpenParams(sessionID: session, path: path)))
        await client.close()
        switch answer {
        case .previewTab(let tab): return tab
        case let other: throw HarnessError.timedOut("preview.open answered \(other)")
        }
    }

    /// Text inside `container` holding `text` (selectable text exposes it as `value`, plain text as `label`).
    private func text(_ text: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    func testAMarkdownPreviewRendersFollowsChangesAndCloses() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let docs = seed.repo.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appending(path: "spec.md")
        try "# Spec\n\nFirst draft\n".write(to: file, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        let tab = try await openPreview("docs/spec.md", in: seed.root.id)
        let surfaceID = Surface.preview(tab.id).id
        XCTAssertTrue(element("tab-\(surfaceID)").waitForExistence(timeout: 10), "the preview tab never showed")
        let name = element("preview-name")
        XCTAssertEqual((name.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name.label, "spec.md")
        let markdown = element("preview-markdown")
        XCTAssertTrue(markdown.waitForExistence(timeout: 10), "the markdown wasn't rendered")
        XCTAssertTrue(text("First draft", in: markdown).waitForExistence(timeout: 10))
        XCTAssertTrue(element("preview-open-default").waitForExistence(timeout: 10), "This Mac's plain document offers Open in Default App")
        XCTAssertFalse(element("preview-save").exists, "Save… is for remote previews")

        // Live: the agent rewrites the file.
        try "# Spec\n\nSecond draft\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(text("Second draft", in: markdown).waitForExistence(timeout: 15), "the preview didn't follow the change")

        // Source toggle: the highlighted source, then rendered again.
        element("preview-source-toggle").click()
        let source = element("preview-source-text")
        XCTAssertTrue(source.waitForExistence(timeout: 10), "Source didn't show the file's text")
        XCTAssertTrue(text("# Spec", in: source).waitForExistence(timeout: 5))
        element("preview-source-toggle").click()
        XCTAssertTrue(markdown.waitForExistence(timeout: 10))

        // Deleted: a banner over the last content; recreated: reloaded.
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(element("preview-deleted-banner").waitForExistence(timeout: 15), "no deleted banner")
        XCTAssertTrue(text("Second draft", in: markdown).exists, "the last content went away")
        try "# Spec\n\nThird draft\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(text("Third draft", in: markdown).waitForExistence(timeout: 15), "the recreated file wasn't reloaded")
        XCTAssertTrue(waitGone(element("preview-deleted-banner")), "the deleted banner stayed")

        // Close: the tab leaves the window and the daemon's layout.
        element("tab-close-\(surfaceID)").click()
        XCTAssertTrue(waitGone(element("tab-\(surfaceID)")), "the preview tab stayed")
        let home = seed.root.id
        _ = try await daemon.poll("the preview tab left the layout", timeout: .seconds(10)) {
            try await daemon.sessions().first { $0.id == home }?.previewTabs?.isEmpty ?? true ? true : nil
        }
    }

    /// #521 (ADR 0007): a previewed Markdown file's non-web link asks first, showing the real destination; Escape cancels.
    func testANonWebLinkInPreviewedMarkdownAsksFirst() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# Hosts\n\n[Connect](ssh://root@example.invalid)\n".write(
            to: seed.repo.appending(path: "hosts.md"), atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("hosts.md", in: seed.root.id)
        let markdown = element("preview-markdown")
        XCTAssertTrue(markdown.waitForExistence(timeout: 10), "the markdown wasn't rendered")
        let link = markdown.links["Connect"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the link wasn't rendered")
        // A `Text` link run is exposed as a link element but reported not hittable (`LinkOpenUITests`): click its centre.
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        let sheet = app.sheets.firstMatch
        let ask = sheet.waitForExistence(timeout: 5) ? sheet : app.dialogs.firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "the link opened without asking")
        XCTAssertTrue(text("Open this link?", in: ask).exists)
        XCTAssertTrue(text("ssh://root@example.invalid", in: ask).exists, "the ask didn't show the destination")
        XCTAssertTrue(ask.buttons["Cancel"].exists && ask.buttons["Open"].exists)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(ask), "Escape didn't cancel")
    }
}
