import XCTest

/// Icons in the project editor (#133, #1583): Settings > Edit… opens it; a symbol, an emoji, an image found in the project and
/// Reset change what the sidebar's tile shows (its accessibility value: `symbol:<name>`, `emoji:<e>`, `image` or `default`).
/// The Image tab's `NSOpenPanel` is not driven here.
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

    private func openEditor() {
        let button = element("settings-project-edit")
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no Edit… in Settings")
        button.click()
        XCTAssertTrue(element("icon-picker-tabs").waitForExistence(timeout: 10), "the project editor didn't open")
    }

    /// Segments are found by title: per-segment ids don't surface on macOS.
    private func chooseTab(_ title: String) {
        let tabs = element("icon-picker-tabs")
        var segment = tabs.radioButtons[title]
        if !segment.exists { segment = tabs.buttons[title] }
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "no \(title) tab")
        segment.click()
    }

    func testSymbolEmojiFoundImageAndResetChangeTheSidebarTile() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try Self.png.write(to: seed.repo.appending(path: "logo.png"))
        launchApp()
        openProjectSettings()
        openEditor()

        // 1. A symbol; the editor stays open after each choice.
        chooseTab("Symbol")
        let search = element("icon-picker-search")
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no symbol search")
        search.click()
        search.typeText("star")
        let star = element("icon-picker-symbol-star.fill")
        XCTAssertTrue(star.waitForExistence(timeout: 10), "no star.fill in the results")
        star.click()
        expectTile("symbol:star.fill")
        XCTAssertTrue(element("project-editor").exists, "a choice closed the editor")

        // 2. An emoji, found by its Unicode name.
        chooseTab("Emoji")
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no emoji search")
        search.click()
        search.typeKey("a", modifierFlags: .command)
        search.typeText("rocket")
        let rocket = element("icon-picker-emoji-🚀")
        XCTAssertTrue(rocket.waitForExistence(timeout: 10), "no rocket in the results")
        rocket.click()
        expectTile("emoji:🚀")

        // 3. The Image tab looks by itself; picking the seeded logo.png makes the tile an image.
        chooseTab("Image")
        XCTAssertTrue(element("icon-picker-choose-image").waitForExistence(timeout: 5), "no Choose File…")
        let candidate = element("icon-picker-candidate-0")
        XCTAssertTrue(candidate.waitForExistence(timeout: 15), "no found image")
        XCTAssertTrue(candidate.label.contains("logo.png"), "the found image isn't logo.png: \(candidate.label)")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "project-editor"
        shot.lifetime = .keepAlways
        add(shot)
        candidate.click()
        expectTile("image")

        // 4. Reset goes back to the default tile.
        element("icon-picker-reset").click()
        expectTile("default")
    }

    func testTheImageTabWithoutImageFilesShowsNothingFound() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        openEditor()
        chooseTab("Image")
        XCTAssertTrue(element("icon-picker-nothing-found").waitForExistence(timeout: 15), "no Nothing found")
        XCTAssertTrue(element("icon-picker-choose-image").exists, "nothing found hides Choose File…")
    }
}
