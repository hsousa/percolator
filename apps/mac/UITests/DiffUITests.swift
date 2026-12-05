import AppKit
import XCTest

/// The Diff tab (#1152): every changed file as a card, the navigator, auto-collapsed cards, Viewed marks and Open.
final class DiffUITests: PercolatorUITestCase {
    private func openDiff() {
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("diff-surface").waitForExistence(timeout: 10))
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// Picks `title` in the scope menu (#1154): a live scope by its exact title, a commit by its subject (its title is
    /// `<short sha> <subject>`). Its items are toggles, which XCUITest reads by title only; the lookup stays inside the
    /// menu (the app's own Session menu has items with "Session" in them).
    private func chooseScope(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let menu = element("diff-scope-menu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10), file: file, line: line)
        menu.click()
        let item = menu.descendants(matching: .menuItem).matching(NSPredicate(format: "title == %@ OR title ENDSWITH %@", title, " \(title)")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(title) in the scope menu", file: file, line: line)
        item.click()
    }

    /// A text holding `text` (a plain Text exposes its string as `value`).
    private static func containing(_ text: String) -> NSPredicate {
        NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
    }

    private func commit(_ message: String, in repo: URL) throws {
        try daemon.git(["add", "-A"], in: repo)
        try daemon.git(
            ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-m", message], in: repo)
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        // A plain Text exposes its string as `value`, a Button's as `label`.
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed, "\(element) never read \(text)", file: file, line: line)
    }

    func testTheDiffTabShowsTheChangedFilesAndFollowsNewChanges() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        XCTAssertTrue(element("diff-card-README.md").waitForExistence(timeout: 10))
        XCTAssertTrue(element("diff-card-body-README.md").waitForExistence(timeout: 10))
        // The code column is one text (a line is not an element of its own).
        XCTAssertTrue(app.staticTexts.matching(Self.containing("changed")).firstMatch.waitForExistence(timeout: 10))
        waitForLabel(element("diff-file-count"), containing: "1 file")

        // A new file written while the tab is open appears without any action.
        try "x\n".write(to: seed.repo.appending(path: "Added.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(element("diff-card-Added.txt").waitForExistence(timeout: 15))
        waitForLabel(element("diff-file-count"), containing: "2 files")
    }

    func testACleanWorkspaceShowsTheEmptyState() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openDiff()
        XCTAssertTrue(element("diff-empty").waitForExistence(timeout: 10))
    }

    func testTheNavigatorTogglesAndAPickScrollsToTheCard() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        // Few enough files for every navigator row to show, long enough for the last card to start off screen.
        for index in 0 ..< 10 {
            let text = (0 ..< 40).map { "line \($0) of file \(index)" }.joined(separator: "\n") + "\n"
            try text.write(to: seed.repo.appending(path: String(format: "file%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        launchApp()
        openDiff()
        XCTAssertTrue(element("diff-card-file00.txt").waitForExistence(timeout: 15))
        let navigator = element("diff-navigator")
        let shownAtFirst = navigator.exists
        element("diff-navigator-toggle").click()
        if shownAtFirst {
            XCTAssertTrue(waitGone(navigator), "the toggle didn't hide the navigator")
            element("diff-navigator-toggle").click()
        }
        XCTAssertTrue(navigator.waitForExistence(timeout: 5), "the toggle didn't show the navigator")

        let last = element("diff-card-file09.txt")
        XCTAssertFalse(last.exists && last.isHittable, "the last card is on screen before the pick")
        let row = element("diff-nav-file09.txt")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        let onScreen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: last)
        XCTAssertEqual(XCTWaiter().wait(for: [onScreen], timeout: 10), .completed, "the pick didn't scroll to the card")
    }

    func testOptionArrowsStepThroughCardsAndOptionClickCollapsesEveryCard() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        for index in 0 ..< 10 {
            let text = (0 ..< 40).map { "line \($0) of file \(index)" }.joined(separator: "\n") + "\n"
            try text.write(to: seed.repo.appending(path: String(format: "file%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        launchApp()
        // ⌘D focuses the tab's cards.
        openDiff()
        XCTAssertTrue(element("diff-card-body-file00.txt").waitForExistence(timeout: 15))
        let last = element("diff-card-file09.txt")
        for _ in 0 ..< 9 { app.typeKey(.downArrow, modifierFlags: .option) }
        let onScreen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: last)
        XCTAssertEqual(XCTWaiter().wait(for: [onScreen], timeout: 10), .completed, "⌥↓ didn't step to the last card")

        // ⌥-click on a chevron: every card collapses.
        let toggle = element("diff-card-toggle-file09.txt")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCUIElement.perform(withKeyModifiers: .option) { toggle.click() }
        XCTAssertTrue(waitGone(element("diff-card-body-file09.txt")), "⌥-click didn't collapse the clicked card")
        XCTAssertTrue(element("diff-card-file00.txt").waitForExistence(timeout: 10))
        XCTAssertFalse(element("diff-card-body-file00.txt").exists, "⌥-click didn't collapse every card")
    }

    func testAnAutoCollapsedCardSaysWhyAndShowDiffExpandsIt() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "{\n  \"pins\": []\n}\n".write(to: seed.repo.appending(path: "Package.resolved"), atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        let reason = element("diff-card-reason-Package.resolved")
        XCTAssertTrue(reason.waitForExistence(timeout: 15))
        waitForLabel(reason, containing: "Lock file")
        let body = element("diff-card-body-Package.resolved")
        XCTAssertFalse(body.exists, "a lock file starts collapsed")

        element("diff-card-show-Package.resolved").click()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "Show Diff didn't expand the card")
        XCTAssertFalse(reason.exists, "an expanded card shows no reason")

        // The chevron collapses it again.
        element("diff-card-toggle-Package.resolved").click()
        XCTAssertTrue(waitGone(body), "the chevron didn't collapse the card")
    }

    func testViewedCollapsesTheCardCountsAndLapsesWhenTheFileChanges() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let readme = seed.repo.appending(path: "README.md")
        try "# demo\nchanged\n".write(to: readme, atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        let body = element("diff-card-body-README.md")
        XCTAssertTrue(body.waitForExistence(timeout: 15))
        waitForLabel(element("diff-viewed-progress"), containing: "0 of 1 viewed")

        element("diff-card-viewed-README.md").click()
        XCTAssertTrue(waitGone(body), "Viewed didn't collapse the card")
        waitForLabel(element("diff-viewed-progress"), containing: "1 of 1 viewed")

        // An edit makes the file new to review: the mark lapses and the card opens again.
        try "# demo\nchanged again\n".write(to: readme, atomically: true, encoding: .utf8)
        XCTAssertTrue(body.waitForExistence(timeout: 15), "the edited file stayed collapsed")
        waitForLabel(element("diff-viewed-progress"), containing: "0 of 1 viewed")
    }

    /// #1153: a changed PNG shows Before and After with their pixel sizes; another binary shows its size change.
    func testAnImageCardShowsBeforeAndAfterAndABinaryItsSizeChange() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let icon = seed.repo.appending(path: "icon.png")
        try Self.png(width: 32, height: 20).write(to: icon)
        try commit("icon", in: seed.repo)
        try Self.png(width: 64, height: 48).write(to: icon)
        try Data([0x00, 0xFF, 0x01, 0xFE, 0x00]).write(to: seed.repo.appending(path: "blob.bin"))
        launchApp()
        openDiff()
        // The icon was committed after the session started: against HEAD it has a Before side.
        chooseScope("Uncommitted")

        let before = element("diff-image-caption-base-icon.png")
        XCTAssertTrue(before.waitForExistence(timeout: 15), "the image card has no Before side")
        waitForLabel(before, containing: "32 × 20")
        waitForLabel(element("diff-image-caption-current-icon.png"), containing: "64 × 48")
        XCTAssertFalse(element("diff-card-reason-icon.png").exists, "an image card starts expanded")

        let size = element("diff-card-size-blob.bin")
        XCTAssertTrue(size.waitForExistence(timeout: 15))
        waitForLabel(size, containing: "New ·")
    }

    private static func png(width: Int, height: Int) throws -> Data {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    func testOpenShowsTheFileInAPreviewTab() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        let open = element("diff-card-open-README.md")
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.click()
        let name = element("preview-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10), "Open didn't show a Preview tab")
        waitForLabel(name, containing: "README.md")
    }

    /// A changed file's Preview tab switches between the file and its diff card (#1158).
    func testAPreviewOfAChangedFileSwitchesToItsChanges() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        let open = element("diff-card-open-README.md")
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.click()
        let picker = element("preview-mode")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "A changed file's preview offers no File | Changes")
        // Segments expose no ids (macOS 27): taken by title.
        picker.radioButtons["Changes"].click()
        let changes = element("preview-changes")
        XCTAssertTrue(changes.waitForExistence(timeout: 10), "Changes didn't show the file's diff")
        XCTAssertTrue(changes.staticTexts.matching(Self.containing("changed")).firstMatch.waitForExistence(timeout: 10), "The diff card shows no hunk")
        picker.radioButtons["File"].click()
        XCTAssertTrue(waitGone(changes), "File didn't go back to the file")
        XCTAssertTrue(element("preview-name").exists)
    }

    /// #1154: the Session scope shows the session's commits with its uncommitted work, Uncommitted only the latter, and a
    /// commit picked in the menu only its own changes.
    func testTheScopeMenuSwitchesBetweenSessionUncommittedAndACommit() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "feature\n".write(to: seed.repo.appending(path: "Feature.txt"), atomically: true, encoding: .utf8)
        try commit("Add the feature", in: seed.repo)
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        launchApp()
        openDiff()
        let feature = element("diff-card-Feature.txt")
        let readme = element("diff-card-README.md")
        XCTAssertTrue(feature.waitForExistence(timeout: 15), "the Session scope misses the committed file")
        XCTAssertTrue(readme.waitForExistence(timeout: 10))
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == 'Session'"), object: element("diff-scope-menu"))
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: 10), .completed, "the scope menu doesn't name the Session scope")

        chooseScope("Uncommitted")
        XCTAssertTrue(waitGone(feature), "Uncommitted still shows the committed file")
        XCTAssertTrue(readme.waitForExistence(timeout: 10))

        chooseScope("Add the feature")
        XCTAssertTrue(feature.waitForExistence(timeout: 15), "the commit's own file is missing")
        XCTAssertTrue(waitGone(readme), "the commit shows uncommitted work")

        chooseScope("Session")
        XCTAssertTrue(readme.waitForExistence(timeout: 15))
        XCTAssertTrue(feature.waitForExistence(timeout: 10))
    }

    /// #1154: an empty Uncommitted scope keeps the menu, so the session's commits stay one pick away.
    func testAnEmptyScopeKeepsTheMenu() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "feature\n".write(to: seed.repo.appending(path: "Feature.txt"), atomically: true, encoding: .utf8)
        try commit("Add the feature", in: seed.repo)
        launchApp()
        openDiff()
        XCTAssertTrue(element("diff-card-Feature.txt").waitForExistence(timeout: 15))
        chooseScope("Uncommitted")
        XCTAssertTrue(element("diff-empty").waitForExistence(timeout: 10))
        chooseScope("Session")
        XCTAssertTrue(element("diff-card-Feature.txt").waitForExistence(timeout: 15))
    }
}
