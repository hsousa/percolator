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

    /// Launches on the root session's agent with Add Files… attaching `file` (the fixture PNG by default).
    private func start(sessions: [String] = ["main"], attaching file: URL? = nil) async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: sessions)
        let attached = try file ?? fixtureImage()
        launchApp(extraArguments: ["-PercolatorUITestAttachFile", attached.path])
        selectRootAgent(timeout: 20)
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

    private func waitForField(toEqual text: String, timeout: TimeInterval = 10) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: element("composer-field"))
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    /// A text in the sent prompt's bubble (the transcript's only bubble) whose value or label contains `text`. The bubble
    /// draws `[Image #n]` / `[File #n]` of an attached item as the run `Image #n` / `File #n`.
    private func bubbleText(containing text: String) -> XCUIElement {
        let bubble = app.scrollViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'prompt-bubble-'")).firstMatch
        return bubble.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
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

    /// #1074: a click on a placed tile previews it (the panel is the system's: a new window of the app).
    func testClickingATileOpensQuickLook() async throws {
        let notes = daemon.home.appending(path: "notes.txt")
        try "some notes\n".write(to: notes, atomically: true, encoding: .utf8)
        try await start(attaching: notes)
        attachViaMenu()
        waitForState(1, "placed")
        let panels = { self.app.windows.count + self.app.dialogs.count }
        let before = panels()
        element("attachment-1").click()
        let opened = expectation(for: NSPredicate { _, _ in panels() > before }, evaluatedWith: nil)
        await fulfillment(of: [opened], timeout: 10)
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
        XCTAssertTrue(element("composer-field").exists, "the composer stays shown above the bottom region")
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
        selectRootAgent()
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
        XCTAssertTrue(waitForFieldText(containing: "[Image #1]", false), "field: \(fieldText())")
        // The chip cut as its token text: pasting it makes a chip again, the same item's.
        field.typeKey("v", modifierFlags: .command)
        waitForState(1, "placed")
        XCTAssertTrue(waitForFieldText(containing: "[Image #1]"), "field: \(fieldText())")
        XCTAssertFalse(element("attachment-2").exists, "pasting the token text attached something")
    }

    // MARK: Chips in the field (#270)

    /// The chip is one character: one Backspace right after it deletes it whole, its item turns detached (`⚠ #1`), and Undo
    /// puts it back.
    func testBackspaceAfterAChipDeletesItWholeAndDetachesItsItem() async throws {
        let notes = daemon.home.appending(path: "notes.txt")
        try "some notes\n".write(to: notes, atomically: true, encoding: .utf8)
        try await start(attaching: notes)
        attachViaMenu()
        XCTAssertTrue(element("attachment-strip").waitForExistence(timeout: 10))
        waitForState(1, "placed")
        XCTAssertTrue(waitForField(toEqual: "[File #1]"), "field: \(fieldText())")
        focusFieldAtEnd()
        element("composer-field").typeKey(.delete, modifierFlags: [])
        waitForState(1, "detached")
        XCTAssertTrue(waitForFieldText(containing: "[File #1]", false), "field: \(fieldText())")
        XCTAssertFalse(fieldText().contains("[File #"), "Backspace left part of the token: \(fieldText())")
        XCTAssertTrue(element("attachment-1").exists, "a detached item stays in the strip")

        element("composer-field").typeKey("z", modifierFlags: .command)
        waitForState(1, "placed")
        XCTAssertTrue(waitForField(toEqual: "[File #1]"), "field: \(fieldText())")
    }

    /// A `/command` typed after a chip still opens the popover, and completing it keeps the chip and leaves the caret after
    /// the command. A turn runs first so claude's list (compact, context, review) is known.
    func testTheSlashPopoverWorksAfterAChip() async throws {
        try await start()
        let field = element("composer-field")
        field.click()
        field.typeText("hello")
        field.typeKey(.return, modifierFlags: [])
        let reply = app.scrollViews["transcript"].firstMatch.staticTexts
            .matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "the first turn never answered")

        attachViaMenu()
        waitForState(1, "placed")
        XCTAssertTrue(waitForField(toEqual: "[Image #1]"), "field: \(fieldText())")
        focusFieldAtEnd()
        app.typeText(" /comp")
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10), "no popover for a command after a chip")
        field.typeKey(.tab, modifierFlags: [])
        XCTAssertTrue(waitForField(toEqual: "[Image #1] /compact "), "field: \(fieldText())")
        waitUntilGone("slash-popover")
        app.typeText("Z")
        XCTAssertTrue(waitForField(toEqual: "[Image #1] /compact Z"), "the caret isn't after the completion: \(fieldText())")
        waitForState(1, "placed")
    }

    /// Shift-Return adds a line and sends nothing; plain Return sends. The bubble shows the chip as the run `Image #1`, not
    /// the raw token, and the attachment row sits under it.
    func testShiftReturnAddsALineAndReturnSendsWithTheChip() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        focusFieldAtEnd()
        let field = element("composer-field")
        app.typeText(" look")
        field.typeKey(.return, modifierFlags: .shift)
        app.typeText("here")
        XCTAssertTrue(waitForField(toEqual: "[Image #1] look\nhere"), "field: \(fieldText())")
        XCTAssertFalse(transcriptAttachment(1).waitForExistence(timeout: 2), "Shift-Return sent the prompt")

        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(transcriptAttachment(1).waitForExistence(timeout: 20), "Return didn't send")
        waitUntilGone("attachment-strip")
        XCTAssertTrue(bubbleText(containing: "Image #1").waitForExistence(timeout: 10), "the bubble doesn't show the chip's run")
        XCTAssertFalse(bubbleText(containing: "[Image #1]").exists, "the bubble shows the raw token")
        XCTAssertTrue(bubbleText(containing: "here").exists)
    }

    /// A typed token naming no attachment is no attached file: no strip item, and it is sent and shown as literal text.
    func testATypedStrayTokenStaysLiteralText() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        focusFieldAtEnd()
        app.typeText(" and [Image #7]")
        XCTAssertTrue(waitForField(toEqual: "[Image #1] and [Image #7]"), "field: \(fieldText())")
        XCTAssertFalse(element("attachment-7").exists, "typing a token attached something")

        element("composer-field").typeKey(.return, modifierFlags: [])
        XCTAssertTrue(transcriptAttachment(1).waitForExistence(timeout: 20), "Return didn't send")
        XCTAssertTrue(bubbleText(containing: "[Image #7]").waitForExistence(timeout: 10), "the stray token isn't literal in the bubble")
        XCTAssertTrue(bubbleText(containing: "Image #1").exists)
        XCTAssertFalse(transcriptAttachment(7).exists)
    }

    /// Tab and Esc (no popover) never edit the field: Tab inserts no tab character, Esc keeps the text, the chip and focus.
    func testTabAndEscapeLeaveTheChipAndTextAlone() async throws {
        try await start()
        attachViaMenu()
        waitForState(1, "placed")
        focusFieldAtEnd()
        let field = element("composer-field")
        app.typeText(" hi")
        XCTAssertTrue(waitForField(toEqual: "[Image #1] hi"), "field: \(fieldText())")

        field.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForField(toEqual: "[Image #1] hi"), "Esc changed the field: \(fieldText())")
        XCTAssertTrue(hasKeyboardFocus(field), "Esc took focus from the field")
        waitForState(1, "placed")

        field.typeKey(.tab, modifierFlags: [])
        XCTAssertFalse(fieldText().contains("\t"), "Tab typed a tab character: \(fieldText())")
        XCTAssertTrue(waitForField(toEqual: "[Image #1] hi"), "Tab changed the field: \(fieldText())")
        waitForState(1, "placed")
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
        selectRootAgent(timeout: 20)
        waitForState(1, "placed")
        XCTAssertTrue(fieldText().contains("[Image #1]"), "field: \(fieldText())")
    }

    /// A 3000x2000 PNG in the daemon's home: larger than every preset (#271).
    private func largeFixtureImage() throws -> URL {
        let url = daemon.home.appending(path: "large.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 2000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 3000, height: 2000).fill()
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    /// #271: the tile's context menu Size ▸ re-sends the image at another size; the token and placement stay.
    func testTheSizeMenuResendsTheImageAtTheChosenSize() async throws {
        try await start(attaching: try largeFixtureImage())
        attachViaMenu()
        waitForState(1, "placed")
        let total = element("attachment-total")
        let before = (total.value as? String) ?? total.label
        element("attachment-1").rightClick()
        let size = app.menuItems["Size"].firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 5))
        size.hover()
        let original = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Original — 3000 × 2000'")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 5), "Size menu items: \(app.menuItems.allElementsBoundByIndex.map(\.title))")
        let small = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Small — 1024 × 683'")).firstMatch
        XCTAssertTrue(small.exists)
        small.click()
        waitForState(1, "placed")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: total)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed, "total stayed \(before)")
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
