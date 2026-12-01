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
        XCTAssertTrue(app.staticTexts["changed"].waitForExistence(timeout: 10))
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
}
