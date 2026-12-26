import PercolatorClient
import PercolatorProtocol
import XCTest

/// Spaces in the sidebar (#1580): the strip, New and Edit Space, moving a project (drag and menu), reordering and both
/// ways of removing a space. The layout lives in the daemon, so each step is checked there too.
final class SidebarSpacesUITests: PercolatorUITestCase {
    /// Projects alpha and beta (a session each) in "Main", and an empty space per name in `spaces`.
    private func open(spaces: [String]) async throws -> [String: Project] {
        var projects: [String: Project] = [:]
        for name in ["alpha", "beta"] {
            projects[name] = try await daemon.seed(projectName: name, sessions: ["\(name)-one"]).project
        }
        for name in spaces { try await createSpace(name) }
        launchApp()
        XCTAssertTrue(element("project-header-beta").waitForExistence(timeout: 20))
        return projects
    }

    private func createSpace(_ name: String) async throws {
        let id = try await daemon.withConnection { _, welcome in SpaceID(host: welcome.hostID, local: UUID().uuidString) }
        try await daemon.applySidebar([.createSpace(id, name: name, icon: .letter, color: .green, index: 99)])
    }

    private func waitForLayout(_ what: String, _ check: @escaping (SidebarLayout) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(10)) { () async throws -> SidebarLayout? in
            let layout = try await self.daemon.sidebar()
            return check(layout) ? layout : nil
        }
    }

    private static func space(of project: Project?, in layout: SidebarLayout) -> String? {
        let id = project.flatMap { layout.space(containing: $0.id) }
        return layout.spaces.first { $0.id == id }?.name
    }

    private func icon(_ name: String) -> XCUIElement { element("space-icon-\(name)") }

    private func center(_ element: XCUIElement) -> XCUICoordinate { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }

    private func drag(_ source: XCUIElement, to target: XCUICoordinate) {
        center(source).click(forDuration: 0.6, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.6)
    }

    /// Segments are found by title: per-segment ids don't surface on macOS.
    private func chooseIconTab(_ title: String) {
        let tabs = element("icon-picker-tabs")
        var segment = tabs.radioButtons[title]
        if !segment.exists { segment = tabs.buttons[title] }
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "no \(title) tab")
        segment.click()
    }

    private func openRemoveSpace(_ name: String) {
        icon(name).rightClick()
        XCTAssertTrue(element("space-menu-remove").waitForExistence(timeout: 5), "no Remove Space… in the menu")
        element("space-menu-remove").click()
    }

    func testCreatingEditingAndSwitchingSpaces() async throws {
        _ = try await open(spaces: [])
        XCTAssertFalse(element("space-strip").exists, "one space shows a strip")

        element("host-button").click()
        XCTAssertTrue(element("host-new-space").waitForExistence(timeout: 5))
        element("host-new-space").click()
        let field = element("space-name-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no New Space form")
        XCTAssertFalse(element("space-form-save").isEnabled, "Create without a name")
        field.click()
        field.typeText("main")
        XCTAssertTrue(element("space-form-problem").waitForExistence(timeout: 5), "no duplicate-name message")
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Side")
        element("icon-picker-symbol-folder").click()
        element("color-#7048E8").click()
        element("space-form-save").click()
        waitUntilGone("space-name-field")
        try await waitForLayout("Side with its look") {
            $0.spaces.last.map { $0.name == "Side" && $0.icon == .symbol("folder") && $0.color == .purple } ?? false
        }

        // The new space is shown, empty; Main comes back with its projects.
        XCTAssertTrue(icon("Side").waitForExistence(timeout: 10))
        waitUntilGone("project-header-alpha")
        icon("Main").click()
        XCTAssertTrue(element("session-row-alpha").waitForExistence(timeout: 10))
        element("session-row-alpha").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        icon("Side").click()
        waitUntilGone("workspace")
        icon("Main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10), "Main didn't bring its session back")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "spaces"
        shot.lifetime = .keepAlways
        add(shot)

        icon("Side").rightClick()
        element("space-menu-edit").click()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no Edit Space form")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Play")
        chooseIconTab("Emoji")
        let search = element("icon-picker-search")
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no emoji search")
        search.click()
        search.typeText("rocket")
        XCTAssertTrue(element("icon-picker-emoji-🚀").waitForExistence(timeout: 10), "no rocket in the results")
        element("icon-picker-emoji-🚀").click()
        element("space-form-save").click()
        try await waitForLayout("Play with its emoji") { $0.spaces.last?.icon == .emoji("🚀") }
        XCTAssertTrue(icon("Play").waitForExistence(timeout: 10), "the space wasn't renamed")
    }

    /// #1581: ⌃1–3, also from a composer; the palette's Switch to Space, Move Project to Space, and a session of another space.
    func testSwitchingAndMovingByKeysAndPalette() async throws {
        let projects = try await open(spaces: ["Work"])
        let beta = try XCTUnwrap(projects["beta"])
        let work = try await daemon.sidebar().spaces.last
        try await daemon.applySidebar([.moveProject(beta.id, group: nil, index: 0, space: try XCTUnwrap(work).id)])
        waitUntilGone("project-header-beta")
        element("session-row-alpha").click()
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
        element("composer-field").click()

        app.typeKey("2", modifierFlags: .control)
        XCTAssertTrue(element("project-header-beta").waitForExistence(timeout: 10), "⌃2 didn't show Work")
        waitUntilGone("project-header-alpha")
        element("session-row-beta").click()
        app.typeKey("1", modifierFlags: .control)
        XCTAssertTrue(element("project-header-alpha").waitForExistence(timeout: 10), "⌃1 didn't show Main")
        waitUntilGone("project-header-beta")
        // The list that slid in takes clicks, and its selection is the window's.
        element("session-row-alpha").click()
        waitForWindowTitle("alpha")

        palette("switch to work")
        XCTAssertTrue(element("project-header-beta").waitForExistence(timeout: 10), "the palette didn't show Work")
        palette("alpha")
        XCTAssertTrue(element("project-header-alpha").waitForExistence(timeout: 10), "opening a session didn't show its space")
        waitUntilGone("project-header-beta")

        palette("move project", closes: false)
        app.typeText("Work")
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        try await waitForLayout("alpha in Work") { Self.space(of: projects["alpha"], in: $0) == "Work" }
        // The window follows its session's project.
        XCTAssertTrue(element("project-header-beta").waitForExistence(timeout: 10), "the window didn't follow alpha")
    }

    private func palette(_ query: String, closes: Bool = true) {
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(element("palette-field").waitForExistence(timeout: 5), "no palette")
        app.typeText(query)
        app.typeKey(.return, modifierFlags: [])
        if closes { waitUntilGone("palette-field") }
    }

    func testMovingAProjectByDragAndByMenuAndReorderingTheIcons() async throws {
        let projects = try await open(spaces: ["Work", "Play"])
        XCTAssertTrue(icon("Work").waitForExistence(timeout: 10))

        drag(element("project-header-alpha"), to: center(icon("Work")))
        try await waitForLayout("alpha in Work") { Self.space(of: projects["alpha"], in: $0) == "Work" }
        waitUntilGone("project-header-alpha")

        element("project-header-beta").rightClick()
        let menu = element("sidebar-menu-move-to-space")
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "no Move to Space")
        menu.hover()
        XCTAssertTrue(menu.menuItems["Play"].waitForExistence(timeout: 5))
        menu.menuItems["Play"].click()
        try await waitForLayout("beta in Play") { Self.space(of: projects["beta"], in: $0) == "Play" }

        icon("Work").click()
        XCTAssertTrue(element("project-header-alpha").waitForExistence(timeout: 10), "Work doesn't list alpha")

        drag(icon("Play"), to: icon("Main").coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        try await waitForLayout("Play first") { $0.spaces.map(\.name) == ["Play", "Main", "Work"] }
        let reordered = try await daemon.sidebar()
        XCTAssertEqual(Self.space(of: projects["beta"], in: reordered), "Play", "a reorder moved a project")
    }

    func testRemovingASpaceMovesItsProjects() async throws {
        let projects = try await open(spaces: ["Work", "Empty"])
        XCTAssertTrue(icon("Empty").waitForExistence(timeout: 10))
        // Without projects it goes at once.
        openRemoveSpace("Empty")
        waitUntilGone("space-icon-Empty")

        openRemoveSpace("Main")
        XCTAssertTrue(element("remove-space-summary").waitForExistence(timeout: 10), "no question")
        element("remove-space-confirm").click()
        try await waitForLayout("both in Work") { layout in
            layout.spaces.map(\.name) == ["Work"] && ["alpha", "beta"].allSatisfy { Self.space(of: projects[$0], in: layout) == "Work" }
        }
        waitUntilGone("space-strip")
        XCTAssertTrue(element("project-header-alpha").waitForExistence(timeout: 10))
    }

    func testRemovingASpaceWithItsProjects() async throws {
        let projects = try await open(spaces: ["Work"])
        let work = try await daemon.sidebar().spaces.last
        let target = try XCTUnwrap(work), alpha = try XCTUnwrap(projects["alpha"])
        try await daemon.applySidebar([.moveProject(alpha.id, group: nil, index: 0, space: target.id)])
        waitUntilGone("project-header-alpha")

        openRemoveSpace("Work")
        XCTAssertTrue(element("remove-space-summary").waitForExistence(timeout: 10), "no question")
        app.radioButtons["Remove projects from Percolator"].click()
        XCTAssertTrue(element("remove-space-detail").waitForExistence(timeout: 5), "it doesn't say what goes")
        element("remove-space-confirm").click()
        try await waitForLayout("Work and alpha gone") { $0.spaces.map(\.name) == ["Main"] && !$0.projectIDs.contains(alpha.id) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: alpha.path), "the project's folder was deleted")
        XCTAssertTrue(element("project-header-beta").exists)
    }
}
