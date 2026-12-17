import PercolatorProtocol
import XCTest

final class FilesTabUITests: PercolatorUITestCase {
    /// `demo` with `Sources/main.swift` committed, `build/` ignored, and README.md changed. The files are committed before
    /// the root session starts: its diff counts later commits, which would mark main.swift added.
    private func seedWorkspace() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(
            projectName: "demo", sessions: ["main"], committedFiles: ["Sources/main.swift": "let greeting = 1\n", ".gitignore": "build/\n"]
        )
        try FileManager.default.createDirectory(at: seed.repo.appending(path: "build"), withIntermediateDirectories: true)
        try "# demo\nchanged\n".write(to: seed.repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        return seed
    }

    /// Launches on the project's home and opens its Files tab with Session > Show Files (⇧⌘E).
    private func openFiles() {
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(element("files-surface").waitForExistence(timeout: 10))
    }

    /// The selectable path text exposes its string as `value` (harness note in `apps/mac/AGENTS.md`).
    private func previewPath() -> String {
        let path = element("files-preview-path")
        return path.value as? String ?? path.label
    }

    func testTheToolbarsAddMenuOpensTheFilesTab() async throws {
        let seed = try await seedWorkspace()
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-files").waitForExistence(timeout: 5), "the Add menu has no Files item")
        element("add-files").click()
        XCTAssertTrue(element("tab-files").waitForExistence(timeout: 10))
        XCTAssertTrue(element("files-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("files-row-README.md").waitForExistence(timeout: 10))

        // The daemon's layout holds the tab before the second open, so that open sees it.
        let home = seed.root.id
        // #666: Files opens beside the transcript.
        _ = try await daemon.poll("the home's layout has a Files tab", timeout: .seconds(10)) {
            try await daemon.sessions().first { $0.id == home }?.effectiveLayout.side.contains(.files) == true ? true : nil
        }
        // A second open focuses the same tab instead of adding another: no second tab shows up while the layout settles.
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(element("files-surface").waitForExistence(timeout: 10))
        let tabs = app.descendants(matching: .any).matching(identifier: "tab-files")
        let second = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count > 1"), object: tabs)
        second.isInverted = true
        XCTAssertEqual(XCTWaiter().wait(for: [second], timeout: 3), .completed, "a second Files tab opened")
        let layout = try await daemon.sessions().first { $0.id == home }?.effectiveLayout
        XCTAssertEqual(layout.map { ($0.main + $0.side + $0.bottom).filter { $0 == .files }.count }, 1)
    }

    func testTheTreeExpandsPreviewsTextAndMarksIgnoredAndChangedFiles() async throws {
        _ = try await seedWorkspace()
        openFiles()
        XCTAssertTrue(element("files-row-Sources").waitForExistence(timeout: 10))
        XCTAssertTrue((element("files-row-build").value as? String ?? "").contains("ignored"))
        XCTAssertTrue(element("files-row-README.md").waitForExistence(timeout: 10))
        // The mark comes from the diff summary, which arrives after the listing.
        let marked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'modified'"), object: element("files-row-README.md"))
        XCTAssertEqual(XCTWaiter().wait(for: [marked], timeout: 15), .completed, "README.md isn't marked modified")

        // A click on the folder's row (not its chevron) opens it; a second click closes it again.
        let sources = element("files-row-Sources")
        sources.click()
        XCTAssertTrue(element("files-row-Sources/main.swift").waitForExistence(timeout: 10), "clicking the folder's row didn't expand it")
        XCTAssertTrue((sources.value as? String ?? "").contains("expanded"))
        sources.click()
        let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("files-row-Sources/main.swift"))
        XCTAssertEqual(XCTWaiter().wait(for: [collapsed], timeout: 5), .completed, "a second click on the folder's row didn't collapse it")
        XCTAssertTrue((sources.value as? String ?? "").contains("collapsed"))
        sources.click()
        XCTAssertTrue(element("files-row-Sources/main.swift").waitForExistence(timeout: 10))
        element("files-row-Sources/main.swift").click()
        XCTAssertTrue(element("files-preview-text").waitForExistence(timeout: 10))
        XCTAssertTrue(element("files-preview").staticTexts["let greeting = 1"].waitForExistence(timeout: 10))
        XCTAssertEqual(previewPath(), "Sources/main.swift")
        // An unchanged file offers no Open in Diff.
        XCTAssertFalse(element("files-open-in-diff").exists)
        // This Mac's files can be revealed in Finder.
        XCTAssertTrue(element("files-reveal").exists)

        // Copy Path puts the workspace-relative path on the pasteboard: pasted into the filter (the app reads its own
        // copy, so no paste-privacy prompt).
        element("files-copy-path").click()
        let filter = element("files-filter")
        filter.click()
        filter.typeKey("v", modifierFlags: .command)
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Sources/main.swift'"), object: filter)
        XCTAssertEqual(XCTWaiter().wait(for: [pasted], timeout: 5), .completed, "Copy Path didn't copy Sources/main.swift")
    }

    /// #1450: a folder's and a file's row at one depth start their names at the same x (icons sit in one slot).
    func testFolderAndFileNamesAtOneDepthStartAtTheSameX() async throws {
        _ = try await seedWorkspace()
        openFiles()
        let folder = element("files-row-Sources")
        let file = element("files-row-README.md")
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        XCTAssertEqual(folder.frame.minX, file.frame.minX, accuracy: 0.5, "a folder's and a file's name start at different x")
    }

    /// Waits for the preview's path to satisfy `format` (an NSPredicate over `value`).
    private func waitForPreviewPath(_ format: String, _ path: String, _ message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, path), object: element("files-preview-path"))
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed, message)
    }

    func testFoldersAreNeverSelectedAndArrowsMoveBetweenFiles() async throws {
        _ = try await seedWorkspace()
        openFiles()
        let readme = element("files-row-README.md")
        XCTAssertTrue(readme.waitForExistence(timeout: 10))
        readme.click()
        XCTAssertTrue(element("files-preview").staticTexts["changed"].waitForExistence(timeout: 10))

        // Clicking a folder only expands it: README.md stays selected and previewed.
        let sources = element("files-row-Sources")
        sources.click()
        XCTAssertTrue(element("files-row-Sources/main.swift").waitForExistence(timeout: 10))
        XCTAssertEqual(previewPath(), "README.md")
        XCTAssertTrue(element("files-preview").staticTexts["changed"].exists, "a folder click blanked the preview")
        // ↑ moves from README.md (still the list's selection) to the file above it.
        app.typeKey(.upArrow, modifierFlags: [])
        waitForPreviewPath("value != %@", "README.md", "↑ didn't move from README.md: a folder click took the selection")

        // ↑ past the first file skips the folders above it (`Sources`, `build`): the selection stays on main.swift, so ↓
        // then leaves it for the next file.
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        waitForPreviewPath("value == %@", "Sources/main.swift", "↑ didn't reach Sources/main.swift")
        app.typeKey(.downArrow, modifierFlags: [])
        waitForPreviewPath("value != %@", "Sources/main.swift", "↓ didn't leave main.swift: ↑ had selected a folder")
        // Arrows never toggle a folder.
        XCTAssertTrue((sources.value as? String ?? "").contains("expanded"))
        XCTAssertTrue((element("files-row-build").value as? String ?? "").contains("collapsed"))
    }

    func testTheFilterFindsFilesAcrossTheWorkspace() async throws {
        _ = try await seedWorkspace()
        openFiles()
        let filter = element("files-filter")
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.click()
        filter.typeText("main")
        XCTAssertTrue(element("files-result-Sources/main.swift").waitForExistence(timeout: 10))
        element("files-result-Sources/main.swift").click()
        XCTAssertTrue(element("files-preview").staticTexts["let greeting = 1"].waitForExistence(timeout: 10))
        XCTAssertEqual(previewPath(), "Sources/main.swift")
    }

    /// At ~800 pt the side panel is at its 220 pt minimum (#784): the tab stays inside it, and the workspace's
    /// accessibility frame stays between the sidebar and the window's edge.
    func testANarrowWindowKeepsTheFilesTabInsideTheSidePanel() async throws {
        _ = try await seedWorkspace()
        launchApp(windowFrame: "40 40 800 720 0 0 1440 900 ")
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(element("files-row-README.md").waitForExistence(timeout: 10))
        element("files-row-README.md").click()
        // The header's widest state: a changed file also offers Open in Diff.
        XCTAssertTrue(element("files-open-in-diff").waitForExistence(timeout: 15))

        let window = app.windows.firstMatch.frame
        let panel = element("inspector-panel").frame.insetBy(dx: -1, dy: 0)
        XCTAssertLessThan(window.width, 850, "the window isn't narrow")
        for id in ["files-surface", "files-tree", "files-preview", "files-open-in-diff", "files-copy-path", "files-reveal"] {
            let frame = element(id).frame
            XCTAssertGreaterThanOrEqual(frame.minX, panel.minX, "\(id) \(frame) starts left of the panel \(panel)")
            XCTAssertLessThanOrEqual(frame.maxX, panel.maxX, "\(id) \(frame) ends right of the panel \(panel)")
        }
        // The buttons don't squeeze the path away: the open file stays named.
        let path = element("files-preview-path").frame
        XCTAssertGreaterThanOrEqual(path.width, 50, "the path \(path) is squeezed out of the header")
        let workspace = element("workspace").frame
        // The sidebar is at least 220 wide (`RootView`).
        XCTAssertGreaterThanOrEqual(workspace.minX, window.minX + 219, "the workspace \(workspace) reaches into the sidebar")
        XCTAssertLessThanOrEqual(workspace.maxX, window.maxX + 1, "the workspace \(workspace) reaches past the window \(window)")
    }

    func testOpenInDiffShowsThatFilesDiff() async throws {
        let repo = try await seedWorkspace().repo
        // Changed files whose cards come before README.md's (#1152): Open in Diff scrolls past them to README.md's card.
        for index in 0 ..< 20 {
            let text = (0 ..< 12).map { "note \($0) of \(index)" }.joined(separator: "\n") + "\n"
            try text.write(to: repo.appending(path: String(format: "Notes%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        openFiles()
        XCTAssertTrue(element("files-row-README.md").waitForExistence(timeout: 10))
        element("files-row-README.md").click()
        XCTAssertTrue(element("files-open-in-diff").waitForExistence(timeout: 15))
        element("files-open-in-diff").click()
        XCTAssertTrue(element("diff-surface").waitForExistence(timeout: 10))
        let card = element("diff-card-README.md")
        let onScreen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: card)
        XCTAssertEqual(XCTWaiter().wait(for: [onScreen], timeout: 15), .completed, "Diff didn't scroll to README.md")
        // The card's code column is one text (#1152): a line is not an element of its own.
        let change = element("diff-card-body-README.md").staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "changed", "changed")).firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 10), "Diff doesn't show README.md's change")
    }

    func testAFileWrittenWhileTheTabIsOpenAppearsAndARemovedOneSaysSo() async throws {
        let repo = try await seedWorkspace().repo
        openFiles()
        XCTAssertTrue(element("files-toggle-Sources").waitForExistence(timeout: 10))
        // The chevron toggles once (it and the row's click are one toggle, never two).
        element("files-toggle-Sources").click()
        XCTAssertTrue(element("files-row-Sources/main.swift").waitForExistence(timeout: 10))
        XCTAssertTrue((element("files-row-Sources").value as? String ?? "").contains("expanded"), "the chevron toggled twice")

        try "let added = 2\n".write(to: repo.appending(path: "Sources/Added.swift"), atomically: true, encoding: .utf8)
        XCTAssertTrue(element("files-row-Sources/Added.swift").waitForExistence(timeout: 15))

        element("files-row-Sources/main.swift").click()
        XCTAssertTrue(element("files-preview-text").waitForExistence(timeout: 10))
        try FileManager.default.removeItem(at: repo.appending(path: "Sources/main.swift"))
        // Committed, so the diff says deleted: either way the preview says it's gone.
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"), object: app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier IN %@", ["files-preview-removed", "files-preview-deleted"])
            ).firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 15), .completed, "the preview doesn't say main.swift is gone")
    }
}
