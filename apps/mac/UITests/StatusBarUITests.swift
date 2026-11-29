import XCTest

/// The status bar under the composer, over `installControlFakeClaude` (a scripted `claude` that answers the daemon's
/// control requests: a Sonnet 5.5 / Opus 5.5 catalog, 21% / 71% usage windows, a 1M context window).
final class StatusBarUITests: PercolatorUITestCase {
    /// Opens the session's agent surface and sends one prompt, so claude runs and the catalog and usage arrive.
    private func openMainAndSendPrompt() {
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch.waitForExistence(timeout: 20)
        )
    }

    /// Waits until the element's label, value or title contains `text` (a menu shows its label in one of them).
    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@", text, text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text)", file: file, line: line)
    }

    /// Opens a status menu and clicks an item by id.
    private func pick(menu: String, item: String) {
        let button = element(menu)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "\(menu) is missing")
        button.click()
        let entry = element(item)
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "\(item) is missing")
        entry.click()
    }

    /// #1072: each setting is picked through the chip's submenus; the chip names the model plus what differs.
    func testPicksEachSettingThroughTheSubmenusOnTheRunningClaude() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        XCTAssertTrue(element("composer-toolbar").waitForExistence(timeout: 10))
        expectSettings("Model Sonnet")
        pickSetting("status-model", "status-model-opus")
        expectSettings("Model Opus")
        pickSetting("status-effort", "status-effort-low")
        expectSettings("Effort Low")
        pickSetting("status-mode", "status-mode-plan")
        expectSettings("Permissions Plan")
        let chip = element("composer-settings")
        XCTAssertTrue(chip.label.contains("Opus") && chip.label.contains("Plan"), "the chip reads \(chip.label)")
    }

    /// #1072: ⇧⇥ in the field cycles the permission mode; ⌘⇧M opens the settings menu.
    func testShiftTabCyclesTheModeAndCommandShiftMOpensTheMenu() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        pickSetting("status-mode", "status-mode-manual")
        expectSettings("Permissions Manual")
        let field = element("composer-field")
        field.click()
        field.typeKey(.tab, modifierFlags: .shift)
        expectSettings("Permissions Accept edits")
        field.typeKey(.tab, modifierFlags: .shift)
        expectSettings("Permissions Plan")

        field.typeKey("m", modifierFlags: [.command, .shift])
        XCTAssertTrue(menuEntry("status-mode").waitForExistence(timeout: 5), "⌘⇧M opened no menu")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(menuEntry("status-mode").waitForNonExistence(timeout: 5))
    }

    /// #1071: one bubble. Under the field, one toolbar row inside the composer's glass: `+`, the settings chip,
    /// live status (tasks, gauge), then Stop/Send. No queue text and no separate status row.
    func testTheToolbarRowSitsInsideTheBubbleUnderTheField() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        XCTAssertTrue(element("status-usage").waitForExistence(timeout: 10))
        let composer = element("composer").frame
        let field = element("composer-field").frame
        let toolbar = element("composer-toolbar")
        XCTAssertTrue(toolbar.exists)
        XCTAssertFalse(element("status-bar").exists, "the separate status row is gone")
        XCTAssertFalse(element("status-slot").exists, "the queue text left the composer")
        XCTAssertTrue(composer.contains(toolbar.frame), "the toolbar row is inside the bubble")
        XCTAssertGreaterThanOrEqual(toolbar.frame.minY, field.maxY - 1, "the row sits under the field")
        // The tasks badge and Stop only show while there is something to say: check those present.
        let order = ["composer-add", "composer-settings", "tasks-chip", "status-usage", "composer-interrupt", "composer-send"]
        let frames = order.compactMap { id -> (String, CGRect)? in
            let item = element(id)
            return item.exists ? (id, item.frame) : nil
        }
        for id in ["composer-add", "composer-settings", "status-usage", "composer-send"] {
            XCTAssertTrue(frames.contains { $0.0 == id }, "\(id) is missing")
        }
        for (id, frame) in frames {
            XCTAssertTrue(composer.contains(frame), "\(id) is outside the bubble")
            XCTAssertEqual(frame.midY, toolbar.frame.midY, accuracy: 4, "\(id) is off the toolbar row")
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.1.maxX, right.1.minX + 1, "\(left.0) should end before \(right.0) starts")
        }
        // Send is dimmed, never hidden, while the field is empty.
        XCTAssertFalse(element("composer-send").isEnabled, "Send is enabled with nothing to send")
    }

    func testTheUsagePopoverShowsContextAndBothWindows() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        let gauge = element("status-usage")
        XCTAssertTrue(gauge.waitForExistence(timeout: 10))
        // The turn's usage and rate-limit windows arrive after the reply; the gauge has a value once they do.
        pick(menu: "status-usage", item: "status-context-usage")
        XCTAssertTrue(element("usage-popover").waitForExistence(timeout: 10))
        expectText("usage-context", contains: "1M")
        expectText("usage-5h", contains: "21%")
        expectText("usage-7d", contains: "71%")
        // #826: 71% four days into the week runs out about a day before the reset.
        expectText("usage-pace", contains: "At this pace you'll hit the weekly limit")
        expectText("usage-7d", contains: "at risk")
    }

    /// #935: the gauge opens a menu (header, Compact, Clear, Usage & limits…); Compact sends `/compact`, Usage & limits… the popover.
    func testTheGaugeMenuCompactsAndOpensUsage() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        pick(menu: "status-usage", item: "status-context-compact")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS '/compact'")).firstMatch.waitForExistence(timeout: 20),
            "Compact sends /compact as a prompt"
        )
        pick(menu: "status-usage", item: "status-context-usage")
        XCTAssertTrue(element("usage-popover").waitForExistence(timeout: 10))
    }

    /// #826: the sidebar footer's account popover says the same of the account the reply's windows went to.
    func testTheAccountPopoverShowsThePaceHeadline() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMainAndSendPrompt()

        XCTAssertTrue(element("status-usage").waitForExistence(timeout: 10))
        let row = element("footer-account-default")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '21%'"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [filled], timeout: 20), .completed, "the reply's windows never reached the footer")
        // #364: the row carries the weekly window beside the 5-hour one.
        XCTAssertTrue(row.label.contains("Weekly limit") && row.label.contains("71%"), "footer row label: \(row.label)")
        row.click()
        XCTAssertTrue(element("account-usage-popover").waitForExistence(timeout: 10))
        expectText("account-usage-pace", contains: "At this pace you'll hit the weekly limit")
        expectText("account-usage-7d", contains: "at risk")
    }
}
