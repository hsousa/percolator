import AppKit
import XCTest

/// Composer attachments (#130): the strip, tokens, paste, send and drafts. Add Files… attaches the file named by
/// `-PercolatorUITestAttachFile` (no open panel); drop on the composer isn't driven (XCUITest can't drag from Finder).
final class AttachmentsUITests: PercolatorUITestCase {
    /// A small PNG in the test daemon's home.
    private func fixtureImage() throws -> URL {
        let url = daemon.home.appending(path: "fixture.png")
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    /// Launches on the home's agent with Add Files… attaching `file` (the fixture PNG by default).
    private func start(sessions: [String] = ["main"], attaching file: URL? = nil) async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: sessions)
        let attached = try file ?? fixtureImage()
        launchApp(extraArguments: ["-PercolatorUITestAttachFile", attached.path])
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
    }

    private func attachViaMenu() {
        element("composer-add").click()
        let item = element("composer-add-files")
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    private func fieldText() -> String { element("composer-field").value as? String ?? "" }

    private func waitForFieldText(containing text: String, _ contains: Bool = true, timeout: TimeInterval = 10) -> Bool {
        let format = contains ? "value CONTAINS %@" : "NOT (value CONTAINS %@)"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, text), object: element("composer-field"))
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForState(_ number: Int, _ value: String, timeout: TimeInterval = 20) {
        XCTAssertTrue(waitForValue(element("attachment-\(number)"), value, timeout: timeout), "attachment-\(number) never became \(value)")
    }

    /// The transcript's attachment tile with token number `number` (row ids are daemon-made: match the suffix).
    private func transcriptAttachment(_ number: Int) -> XCUIElement {
        app.scrollViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'prompt-attachment-' AND identifier ENDSWITH %@", "-\(number)"))
            .firstMatch
    }

    /// Clicks the field and puts the caret at the end of its text (a click lands wherever it lands).
    private func focusFieldAtEnd() {
        let field = element("composer-field")
        field.click()
        field.typeKey(.downArrow, modifierFlags: .command)
    }

    private func putImageOnPasteboard() throws {
        let data = try Data(contentsOf: try fixtureImage())
        NSPasteboard.general.clearContents()
        XCTAssertTrue(NSPasteboard.general.setData(data, forType: .png))
    }

    private func removeAttachment(_ number: Int) {
        element("attachment-\(number)").hover()
        let remove = element("attachment-remove-\(number)")
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.click()
    }

    func testAttachingShowsTheStripAndPlacesTheToken() async throws {
        try await start()
        attachViaMenu()
        XCTAssertTrue(element("attachment-strip").waitForExistence(timeout: 10))
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[Image #1]"), "field: \(fieldText())")
        let total = element("attachment-total")
        XCTAssertTrue(((total.value as? String) ?? total.label).contains("1 attachment"))
    }

    func testAttachingAFileTokensItAsAFile() async throws {
        let notes = daemon.home.appending(path: "notes.txt")
        try "some notes\n".write(to: notes, atomically: true, encoding: .utf8)
        try await start(attaching: notes)
        attachViaMenu()
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[File #1]"), "field: \(fieldText())")
    }

    func testTheShortcutAddsFilesWhileTheComposerIsFocused() async throws {
        try await start()
        element("composer-field").click()
        app.typeKey("a", modifierFlags: [.command, .shift])
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[Image #1]"), "field: \(fieldText())")
        XCTAssertFalse(element("attachment-2").exists, "⇧⌘A attached twice")
    }

    func testPastingAnImageAttachesItAndTextStillPastes() async throws {
        try await start()
        let field = element("composer-field")
        field.click()
        try putImageOnPasteboard()
        field.typeKey("v", modifierFlags: .command)
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[Image #1]"), "field: \(fieldText())")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("plain words", forType: .string)
        field.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(waitForFieldText(containing: "plain words"), "field: \(fieldText())")
        XCTAssertFalse(element("attachment-2").exists)
    }

    func testPasteWhileTheTerminalHasFocusIsNotTheComposers() async throws {
        try await start()
        element("composer-field").click()
        app.typeKey("t", modifierFlags: .command)
        let terminal = element("terminal-surface")
        XCTAssertTrue(terminal.waitForExistence(timeout: 30))
        XCTAssertTrue(element("composer-field").exists, "the composer stays shown above the bottom panel")
        terminal.click()
        try putImageOnPasteboard()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertFalse(element("attachment-strip").waitForExistence(timeout: 3), "the composer took the terminal's paste")
        // Control: the same pasteboard attaches once the composer has focus.
        element("composer-field").click()
        element("composer-field").typeKey("v", modifierFlags: .command)
        waitForState(1, "placed")
    }

    /// ⌘V into another text field (the Files tab's filter) is that field's, even with the composer's view kept alive.
    func testPasteWhileTheFilesFilterHasFocusIsNotTheComposers() async throws {
        try await start()
        element("composer-field").click()
        app.typeKey("e", modifierFlags: [.command, .shift])
        let filter = element("files-filter")
        XCTAssertTrue(filter.waitForExistence(timeout: 15))
        filter.click()
        try putImageOnPasteboard()
        app.typeKey("v", modifierFlags: .command)
        selectHomeAgent()
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
        XCTAssertFalse(element("attachment-strip").waitForExistence(timeout: 3), "the composer took the filter's paste")
        // Control: the same pasteboard attaches once the composer has focus.
        element("composer-field").click()
        element("composer-field").typeKey("v", modifierFlags: .command)
        waitForState(1, "placed")
    }

    func testCuttingTheTokenDetachesAndPastingItBackPlaces() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        let field = element("composer-field")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey("x", modifierFlags: .command)
        waitForState(1, "detached")
        field.typeKey("v", modifierFlags: .command)
        waitForState(1, "placed")
        XCTAssertFalse(element("attachment-2").exists, "pasting the token text attached something")
    }

    func testSendingShowsTheAttachmentRowInTheTranscript() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        focusFieldAtEnd()
        app.typeText(" what is this")
        XCTAssertTrue(waitForFieldText(containing: "what is this"))
        element("composer-send").click()
        XCTAssertTrue(transcriptAttachment(1).waitForExistence(timeout: 20))
        waitUntilGone("attachment-strip")
        XCTAssertTrue(waitForFieldText(containing: "[Image #1]", false), "field: \(fieldText())")
    }

    func testTheTranscriptKeepsTheTokenNumberAfterAGap() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        attachViaMenu()
        waitForState(2, "placed")
        removeAttachment(1)
        waitUntilGone("attachment-1")
        XCTAssertFalse(fieldText().contains("[Image #1]"), "field: \(fieldText())")
        XCTAssertTrue(fieldText().contains("[Image #2]"), "field: \(fieldText())")
        element("composer-send").click()
        XCTAssertTrue(transcriptAttachment(2).waitForExistence(timeout: 20))
        XCTAssertFalse(transcriptAttachment(1).exists)
    }

    func testTheDraftSurvivesASessionSwitch() async throws {
        try await start(sessions: ["main", "other"])
        attachViaMenu()
        waitForState(1, "placed")
        let row = element("session-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        waitForWindowTitle("other")
        waitUntilGone("attachment-strip")
        selectHomeAgent(timeout: 20)
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[Image #1]"), "field: \(fieldText())")
    }

    func testRemovingAnItemDeletesItsToken() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        removeAttachment(1)
        waitUntilGone("attachment-strip")
        XCTAssertFalse(fieldText().contains("[Image #1]"), "field: \(fieldText())")
    }
}
