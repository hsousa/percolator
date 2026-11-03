import XCTest

/// The project icon picker (#133): Settings > Project > icon tile opens the popover; a symbol, a searched project image and Reset
/// change what the sidebar's tile shows (its accessibility value: `symbol:<name>`, `image` or `default`). The Image
/// tab's `NSOpenPanel` is not driven here.
final class IconPickerUITests: PercolatorUITestCase {
    /// A 1x1 PNG: the project search needs a real image file.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private let tile = "project-tile-demo"

    private func expectTile(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "value == %@", value)
        let wait = XCTNSPredicateExpectation(predicate: predicate, object: element(tile))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 10), .completed,
                       "the sidebar tile is \(String(describing: element(tile).value)), not \(value)", file: file, line: line)
    }

    private func openPicker() {
        let button = element("settings-icon")
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no icon tile in Settings")
        button.click()
        XCTAssertTrue(element("icon-picker-tabs").waitForExistence(timeout: 10), "the icon popover didn't open")
    }

    /// Segments are found by title: per-segment ids don't surface on macOS.
    private func chooseTab(_ title: String) {
        let tabs = element("icon-picker-tabs")
        var segment = tabs.radioButtons[title]
        if !segment.exists { segment = tabs.buttons[title] }
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "no \(title) tab")
        segment.click()
    }

    func testSymbolSearchedImageAndResetChangeTheSidebarTile() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try Self.png.write(to: seed.repo.appending(path: "logo.png"))
        launchApp()
        openProjectSettings()

        // 1. A symbol from the Symbol tab.
        openPicker()
        chooseTab("Symbol")
        let search = element("icon-picker-search")
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no symbol search")
        search.click()
        search.typeText("star")
        let star = element("icon-picker-symbol-star.fill")
        XCTAssertTrue(star.waitForExistence(timeout: 10), "no star.fill in the results")
        star.click()
        waitUntilGone("icon-picker-tabs")
        expectTile("symbol:star.fill")

        // 2. Search finds the seeded logo.png; picking it makes the tile an image.
        openPicker()
        chooseTab("Search")
        let searchProject = element("icon-picker-search-project")
        XCTAssertTrue(searchProject.waitForExistence(timeout: 5), "no Search project button")
        searchProject.click()
        let candidate = element("icon-picker-candidate-0")
        XCTAssertTrue(candidate.waitForExistence(timeout: 15), "no icon candidate")
        XCTAssertTrue(candidate.label.contains("logo.png"), "the candidate isn't logo.png: \(candidate.label)")
        candidate.click()
        waitUntilGone("icon-picker-tabs")
        expectTile("image")

        // 3. Reset goes back to the default tile.
        openPicker()
        let reset = element("icon-picker-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "no Reset")
        reset.click()
        waitUntilGone("icon-picker-tabs")
        expectTile("default")
    }

    func testSearchWithoutIconFilesShowsNothingFound() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        openPicker()
        chooseTab("Search")
        let searchProject = element("icon-picker-search-project")
        XCTAssertTrue(searchProject.waitForExistence(timeout: 5), "no Search project button")
        searchProject.click()
        XCTAssertTrue(element("icon-picker-nothing-found").waitForExistence(timeout: 15), "no Nothing found")
    }
}
