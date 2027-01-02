import PercolatorProtocol
import XCTest

/// Add Project (#208): the palette step browses the host's folders through the daemon, opening in the newest project's
/// folder; a folder that is already a project is marked and can't be added again.
final class AddProjectUITests: PercolatorUITestCase {
    /// Opens the palette step and waits for its folder list.
    private func openStep() {
        element("sidebar-add-menu").click()
        let item = element("sidebar-add-project")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Project… in the Add menu")
        item.click()
        XCTAssertTrue(element("palette-add-project-list").waitForExistence(timeout: 10), "the Add Project palette step didn't open")
    }

    /// Waits for Add's title to name `name` (a row click selects after the double-click interval).
    private func waitForAddTitle(naming name: String, timeout: TimeInterval = 5) {
        let add = element("palette-add-project-add")
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: add)
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: timeout), .completed, "Add reads \(add.label), not \(name)")
    }

    /// The breadcrumb whose path ends with `component` (paths are realpath-canonical, e.g. `/private/tmp/…`).
    private func crumb(endingWith component: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'palette-add-project-crumb-' AND identifier ENDSWITH %@", "/" + component))
            .firstMatch
    }

    func testAddsASiblingRepoFromTheProjectsFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        let row = element("palette-add-project-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the step didn't open in the projects' folder")
        row.click()
        let add = element("palette-add-project-add")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        waitForAddTitle(naming: "other")
        XCTAssertTrue(add.isEnabled)
        add.click()
        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 10), "the added project isn't in the sidebar")
        waitUntilGone("palette-add-project-list")
    }

    /// The project lands in the space picked in the footer, not the shown one; with one space there is nothing to pick (#1725).
    func testAddsToTheSpacePickedInTheFooter() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        XCTAssertFalse(element("palette-add-project-space").exists, "one space offers a choice")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-add-project-list")

        let side = try await daemon.withConnection { _, welcome in SpaceID(host: welcome.hostID, local: UUID().uuidString) }
        try await daemon.applySidebar([.createSpace(side, name: "Side", icon: .symbol("star"), color: .green, index: 99)])
        XCTAssertTrue(element("space-icon-Side").waitForExistence(timeout: 10))
        openStep()
        let space = element("palette-add-project-space")
        XCTAssertTrue(space.waitForExistence(timeout: 5), "no space in the footer")
        // A menu button shows its value in one of them.
        func reads(_ name: String) -> Bool {
            let predicate = NSPredicate(format: "label CONTAINS %@ OR title CONTAINS %@ OR value CONTAINS %@", name, name, name)
            return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: space)], timeout: 5) == .completed
        }
        XCTAssertTrue(reads("Main"), "the shown space isn't preset: \(space.debugDescription)")
        space.click()
        let item = app.menuItems["Side"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Side isn't in the menu")
        item.click()
        XCTAssertTrue(reads("Side"), "the footer reads \(space.debugDescription)")
        // Side has no project: the folder stays beside the one used last anywhere.
        element("palette-add-project-row-other").click()
        waitForAddTitle(naming: "other")
        element("palette-add-project-add").click()
        waitUntilGone("palette-add-project-list")
        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 10), "the added project's space isn't shown")
        let layout = try await daemon.sidebar()
        XCTAssertEqual(layout.entries(in: side).count, 1, "other isn't in Side")
    }

    /// A folder that isn't a repository offers the ones in it (#1727): ↵ adds all of them, to the folder's space.
    func testReturnAddsTheRepositoriesInAFolder() async throws {
        try await pickAFolderOfRepositories()
        let note = element("palette-add-project-offer")
        XCTAssertTrue((note.label + (note.value as? String ?? "")).contains("isn’t a repository"), "it reads \(note.debugDescription)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-offer"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-add-project-list")
        for name in ["Api", "Docs", "Web"] {
            XCTAssertTrue(element("project-header-\(name)").waitForExistence(timeout: 10), "\(name) isn't in the sidebar")
        }
    }

    func testAddsOnlyTheRepositoriesLeftSelected() async throws {
        try await pickAFolderOfRepositories()
        element("palette-add-project-offer-docs").click()
        waitForAddTitle(naming: "Add 2 Projects")
        element("palette-add-project-add").click()
        waitUntilGone("palette-add-project-list")
        XCTAssertTrue(element("project-header-Api").waitForExistence(timeout: 10), "api isn't in the sidebar")
        XCTAssertTrue(element("project-header-Web").waitForExistence(timeout: 10), "web isn't in the sidebar")
        XCTAssertFalse(element("project-header-Docs").exists, "docs was added")
    }

    func testAddsAFolderOfRepositoriesAsOneProject() async throws {
        try await pickAFolderOfRepositories()
        element("palette-add-project-as-one").click()
        waitUntilGone("palette-add-project-list")
        XCTAssertTrue(element("project-header-Shop").waitForExistence(timeout: 10), "the folder isn't in the sidebar")
        XCTAssertFalse(element("project-header-Api").exists, "a repository was added too")
    }

    /// The step with `shop` picked, which holds `api`, `docs` and `web`, all on offer.
    private func pickAFolderOfRepositories() async throws {
        _ = try await daemon.seed(projectName: "demo")
        for name in ["api", "docs", "web"] { try daemon.makeRepository(named: name, parent: "repos/shop") }
        launchApp()
        openStep()
        let row = element("palette-add-project-row-shop")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        waitForAddTitle(naming: "Add 3 Projects", timeout: 10)
    }

    /// Repositories with agent conversations are suggested (#1728): none preselected, only the picked ones are added.
    func testAddsTheRepositoriesPickedFromTheSuggestions() async throws {
        _ = try await daemon.seed(projectName: "demo")
        for (age, name) in ["api", "docs", "web"].enumerated() {
            try daemon.leaveConversations(age + 1, in: try daemon.makeRepository(named: name), hoursAgo: age + 1)
        }
        try daemon.makeRepository(named: "unused")
        launchApp()
        openStep()
        let place = element("palette-add-project-used")
        XCTAssertTrue(place.waitForExistence(timeout: 20), "no suggestions in the places")
        place.click()
        XCTAssertTrue(element("palette-add-project-used-title").waitForExistence(timeout: 5))
        let add = element("palette-add-project-add")
        XCTAssertFalse(add.isEnabled, "something is preselected: \(add.label)")
        XCTAssertTrue(suggestion("api").waitForExistence(timeout: 5), "api isn't suggested")
        XCTAssertFalse(suggestion("unused").exists, "a repository without conversations is suggested")
        XCTAssertFalse(suggestion("demo").exists, "a project is suggested")
        suggestion("api").click()
        suggestion("web").click()
        waitForAddTitle(naming: "Add 2 Projects")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-suggestions"
        shot.lifetime = .keepAlways
        self.add(shot)
        add.click()
        waitUntilGone("palette-add-project-list")
        waitUntilGone("palette-add-project-used-title")
        XCTAssertTrue(element("project-header-Api").waitForExistence(timeout: 10), "api isn't in the sidebar")
        XCTAssertTrue(element("project-header-Web").waitForExistence(timeout: 10), "web isn't in the sidebar")
        XCTAssertFalse(element("project-header-Docs").exists, "docs was added")
    }

    /// A suggestion's checkbox (ids hold realpath-canonical paths).
    private func suggestion(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'palette-add-project-used-/' AND identifier ENDSWITH %@", "/" + name))
            .firstMatch
    }

    /// A folder above home is warned about as soon as it is picked, and Add stays on offer (#544).
    func testWarnsAboutAFolderAboveHome() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10))
        element("palette-add-project-row-other").click()
        waitForAddTitle(naming: "other")
        XCTAssertFalse(element("palette-add-project-risk").exists, "an ordinary folder is warned about")
        element("palette-add-project-crumb-/").click()
        let users = element("palette-add-project-row-Users")
        XCTAssertTrue(users.waitForExistence(timeout: 10), "the crumb didn't open /")
        // By key: the row is below the fold, and the list follows the selection.
        let add = element("palette-add-project-add")
        for _ in 0..<40 where !add.label.contains("Users") { app.typeKey(.downArrow, modifierFlags: []) }
        waitForAddTitle(naming: "Users")
        let risk = element("palette-add-project-risk")
        XCTAssertTrue(risk.waitForExistence(timeout: 5), "no warning for /Users")
        XCTAssertTrue((risk.label + (risk.value as? String ?? "")).contains("contains the home folder"), "it reads \(risk.debugDescription)")
        XCTAssertTrue(add.isEnabled, "the warning stops Add")
        XCTAssertTrue(users.isHittable, "the warning hides the row it is about")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-risk"
        shot.lifetime = .keepAlways
        self.add(shot)
    }

    /// ↑/↓ select a folder and ↵ adds it, from the keyboard alone (#916).
    func testArrowKeysSelectAndReturnAdds() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10))
        // Entries are listed by name: demo (already a project, focused as the folder loads), other.
        app.typeKey(.downArrow, modifierFlags: [])
        waitForAddTitle(naming: "other")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 10), "↵ didn't add the project")
        waitUntilGone("palette-add-project-list")
    }

    func testAnExistingProjectIsMarkedAndShowItSelectsIt() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        let row = element("palette-add-project-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("In Percolator"), "the row reads \(row.label)")
        row.click()
        XCTAssertTrue(element("palette-add-project-existing-note").waitForExistence(timeout: 5))
        XCTAssertFalse(element("palette-add-project-add").isEnabled, "Add is offered for an existing project")
        element("palette-add-project-show-existing").click()
        waitUntilGone("palette-add-project-list")
        // Show It selects the project's page (#892).
        waitForWindowTitle("demo")
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "Show It didn't open the project page")
    }

    /// The chevron opens a folder; Back and Forward retrace it.
    func testBackAndForwardRetraceTheFoldersOpenedByTheChevron() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        let other = element("palette-add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        XCTAssertFalse(element("palette-add-project-back").isEnabled)
        element("palette-add-project-open-other").click()
        waitUntilGone("palette-add-project-row-other")
        waitForAddTitle(naming: "other")
        element("palette-add-project-back").click()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10), "Back didn't return")
        XCTAssertTrue(element("palette-add-project-forward").isEnabled)
        element("palette-add-project-forward").click()
        waitUntilGone("palette-add-project-row-other")
        waitForAddTitle(naming: "other")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-add-project-list")
    }

    func testDoubleClickOpensAFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        let other = element("palette-add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.doubleClick()
        waitUntilGone("palette-add-project-row-other")
        XCTAssertTrue(element("palette-add-project-back").isEnabled, "double-click didn't navigate")
    }

    /// Finder's keys: ⌘↓ opens the selected folder, ⌘↑ returns to the enclosing one.
    func testCommandDownOpensTheSelectedFolderAndCommandUpGoesToTheParent() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        let other = element("palette-add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.click()
        waitForAddTitle(naming: "other")
        app.typeKey(.downArrow, modifierFlags: .command)
        waitUntilGone("palette-add-project-row-other")
        waitForAddTitle(naming: "other")
        app.typeKey(.upArrow, modifierFlags: .command)
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10), "⌘↑ didn't go to the parent")
        XCTAssertTrue(element("palette-add-project-row-demo").waitForExistence(timeout: 5))
    }

    /// The seeded project's parent is a Project Folders row, and a breadcrumb above the shown folder navigates up.
    func testProjectFoldersListTheParentAndACrumbNavigatesUp() async throws {
        let seed = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10))
        // Matched by suffix: the daemon reports realpath-canonical paths (`/private/tmp/…`).
        let parent = seed.repo.deletingLastPathComponent()
        let grandparent = parent.deletingLastPathComponent()
        let suffix = "/\(grandparent.lastPathComponent)/\(parent.lastPathComponent)"
        let folder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'palette-add-project-folder-' AND identifier ENDSWITH %@", suffix))
            .firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "no Project Folders row for \(parent.path)")
        XCTAssertTrue(folder.label.hasSuffix(", 1 project"), "the row reads \(folder.label)")

        let crumb = crumb(endingWith: grandparent.lastPathComponent)
        XCTAssertTrue(crumb.waitForExistence(timeout: 5), "no breadcrumb for \(grandparent.path)")
        crumb.click()
        XCTAssertTrue(element("palette-add-project-row-repos").waitForExistence(timeout: 10), "the crumb didn't open the enclosing folder")
        waitUntilGone("palette-add-project-row-other")
    }

    /// Picking a Project Folders row opens that folder (here: back from inside `other` to the projects' folder).
    func testAProjectFolderRowOpensItsFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10))
        element("palette-add-project-open-other").click()
        waitUntilGone("palette-add-project-row-other")
        let folder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'palette-add-project-folder-' AND identifier ENDSWITH %@", "/repos"))
            .firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "no Project Folders row for repos")
        folder.click()
        XCTAssertTrue(element("palette-add-project-row-demo").waitForExistence(timeout: 10), "the Project Folders row didn't open its folder")
    }

    /// Projects are repo roots: inside a repo, a plain subfolder targets the repo, and the footer says why.
    func testASubfolderOfARepoTargetsTheRepo() async throws {
        _ = try await daemon.seed(projectName: "demo")
        let other = try daemon.makeRepository(named: "other")
        try FileManager.default.createDirectory(at: other.appending(path: "docs"), withIntermediateDirectories: true)
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-other").waitForExistence(timeout: 10))
        XCTAssertFalse(element("palette-add-project-repo-note").exists, "the note shows for a repo")
        element("palette-add-project-open-other").click()
        XCTAssertTrue(element("palette-add-project-row-docs").waitForExistence(timeout: 10), "didn't open other")
        // Opening a folder selects its first entry (`docs`), so the note is there at once.
        XCTAssertTrue(element("palette-add-project-repo-note").waitForExistence(timeout: 5), "no note for a subfolder of the repo")
        waitForAddTitle(naming: "other")
        XCTAssertTrue(element("palette-add-project-add").isEnabled)
    }

    /// Inside an existing project, a subfolder points at that project: Add is off and Show It is offered.
    func testASubfolderOfAnExistingProjectIsThatProject() async throws {
        let seed = try await daemon.seed(projectName: "demo")
        try FileManager.default.createDirectory(at: seed.repo.appending(path: "src"), withIntermediateDirectories: true)
        launchApp()
        openStep()
        XCTAssertTrue(element("palette-add-project-row-demo").waitForExistence(timeout: 10))
        element("palette-add-project-open-demo").click()
        let src = element("palette-add-project-row-src")
        XCTAssertTrue(src.waitForExistence(timeout: 10), "didn't open demo")
        XCTAssertTrue(element("palette-add-project-existing-note").waitForExistence(timeout: 5), "the project's own folder isn't marked existing")
        XCTAssertFalse(element("palette-add-project-add").isEnabled, "Add is offered inside an existing project")
        src.click()
        XCTAssertTrue(element("palette-add-project-repo-note").waitForExistence(timeout: 5), "no note for a subfolder of the project")
        XCTAssertTrue(element("palette-add-project-existing-note").exists)
        XCTAssertFalse(element("palette-add-project-add").isEnabled, "Add is offered for a subfolder of an existing project")
    }
}
