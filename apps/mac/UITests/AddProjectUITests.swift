import PercolatorProtocol
import XCTest

/// Add Project (#208): the sheet browses the host's folders through the daemon, opening in the newest project's
/// folder; a folder that is already a project is marked and can't be added again.
final class AddProjectUITests: PercolatorUITestCase {
    /// Opens the sheet and waits for its folder list.
    private func openSheet() {
        element("sidebar-add-menu").click()
        let item = element("sidebar-add-project")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Project… in the Add menu")
        item.click()
        XCTAssertTrue(element("add-project-list").waitForExistence(timeout: 10), "the Add Project sheet didn't open")
    }

    /// Waits for Add's title to name `name` (a row click selects after the double-click interval).
    private func waitForAddTitle(naming name: String, timeout: TimeInterval = 5) {
        let add = element("add-project-add")
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: add)
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: timeout), .completed, "Add reads \(add.label), not \(name)")
    }

    /// The breadcrumb whose path ends with `component` (paths are realpath-canonical, e.g. `/private/tmp/…`).
    private func crumb(endingWith component: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'add-project-crumb-' AND identifier ENDSWITH %@", "/" + component))
            .firstMatch
    }

    func testAddsASiblingRepoFromTheProjectsFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        let row = element("add-project-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the sheet didn't open in the projects' folder")
        row.click()
        let add = element("add-project-add")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        waitForAddTitle(naming: "other")
        XCTAssertTrue(add.isEnabled)
        add.click()
        XCTAssertTrue(element("project-header-other").waitForExistence(timeout: 10), "the added project isn't in the sidebar")
        waitUntilGone("add-project-list")
    }

    func testAnExistingProjectIsMarkedAndShowItSelectsIt() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        let row = element("add-project-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("In Percolator"), "the row reads \(row.label)")
        row.click()
        XCTAssertTrue(element("add-project-existing-note").waitForExistence(timeout: 5))
        XCTAssertFalse(element("add-project-add").isEnabled, "Add is offered for an existing project")
        element("add-project-show-existing").click()
        waitUntilGone("add-project-list")
        // Show It selects the project's page (#892).
        waitForWindowTitle("demo")
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "Show It didn't open the project page")
    }

    /// The chevron opens a folder; Back and Forward retrace it.
    func testBackAndForwardRetraceTheFoldersOpenedByTheChevron() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        let other = element("add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        XCTAssertFalse(element("add-project-back").isEnabled)
        element("add-project-open-other").click()
        waitUntilGone("add-project-row-other")
        waitForAddTitle(naming: "other")
        element("add-project-back").click()
        XCTAssertTrue(element("add-project-row-other").waitForExistence(timeout: 10), "Back didn't return")
        XCTAssertTrue(element("add-project-forward").isEnabled)
        element("add-project-forward").click()
        waitUntilGone("add-project-row-other")
        waitForAddTitle(naming: "other")
        element("add-project-cancel").click()
        waitUntilGone("add-project-list")
    }

    func testDoubleClickOpensAFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        let other = element("add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.doubleClick()
        waitUntilGone("add-project-row-other")
        XCTAssertTrue(element("add-project-back").isEnabled, "double-click didn't navigate")
    }

    /// Finder's keys: ⌘↓ opens the selected folder, ⌘↑ returns to the enclosing one.
    func testCommandDownOpensTheSelectedFolderAndCommandUpGoesToTheParent() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        let other = element("add-project-row-other")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.click()
        waitForAddTitle(naming: "other")
        app.typeKey(.downArrow, modifierFlags: .command)
        waitUntilGone("add-project-row-other")
        waitForAddTitle(naming: "other")
        app.typeKey(.upArrow, modifierFlags: .command)
        XCTAssertTrue(element("add-project-row-other").waitForExistence(timeout: 10), "⌘↑ didn't go to the parent")
        XCTAssertTrue(element("add-project-row-demo").waitForExistence(timeout: 5))
    }

    /// The seeded project's parent is a Project Folders row, and a breadcrumb above the shown folder navigates up.
    func testProjectFoldersListTheParentAndACrumbNavigatesUp() async throws {
        let seed = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        XCTAssertTrue(element("add-project-row-other").waitForExistence(timeout: 10))
        // Matched by suffix: the daemon reports realpath-canonical paths (`/private/tmp/…`).
        let parent = seed.repo.deletingLastPathComponent()
        let grandparent = parent.deletingLastPathComponent()
        let suffix = "/\(grandparent.lastPathComponent)/\(parent.lastPathComponent)"
        let folder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'add-project-folder-' AND identifier ENDSWITH %@", suffix))
            .firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "no Project Folders row for \(parent.path)")
        XCTAssertTrue(folder.label.hasSuffix(", 1 project"), "the row reads \(folder.label)")

        let crumb = crumb(endingWith: grandparent.lastPathComponent)
        XCTAssertTrue(crumb.waitForExistence(timeout: 5), "no breadcrumb for \(grandparent.path)")
        crumb.click()
        XCTAssertTrue(element("add-project-row-repos").waitForExistence(timeout: 10), "the crumb didn't open the enclosing folder")
        waitUntilGone("add-project-row-other")
    }

    /// Picking a Project Folders row opens that folder (here: back from inside `other` to the projects' folder).
    func testAProjectFolderRowOpensItsFolder() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        launchApp()
        openSheet()
        XCTAssertTrue(element("add-project-row-other").waitForExistence(timeout: 10))
        element("add-project-open-other").click()
        waitUntilGone("add-project-row-other")
        let folder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'add-project-folder-' AND identifier ENDSWITH %@", "/repos"))
            .firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "no Project Folders row for repos")
        folder.click()
        XCTAssertTrue(element("add-project-row-demo").waitForExistence(timeout: 10), "the Project Folders row didn't open its folder")
    }

    /// Projects are repo roots: inside a repo, a plain subfolder targets the repo, and the footer says why.
    func testASubfolderOfARepoTargetsTheRepo() async throws {
        _ = try await daemon.seed(projectName: "demo")
        let other = try daemon.makeRepository(named: "other")
        try FileManager.default.createDirectory(at: other.appending(path: "docs"), withIntermediateDirectories: true)
        launchApp()
        openSheet()
        XCTAssertTrue(element("add-project-row-other").waitForExistence(timeout: 10))
        element("add-project-open-other").click()
        let docs = element("add-project-row-docs")
        XCTAssertTrue(docs.waitForExistence(timeout: 10), "didn't open other")
        XCTAssertFalse(element("add-project-repo-note").exists, "the note shows at the repo root itself")
        docs.click()
        XCTAssertTrue(element("add-project-repo-note").waitForExistence(timeout: 5), "no note for a subfolder of the repo")
        waitForAddTitle(naming: "other")
        XCTAssertTrue(element("add-project-add").isEnabled)
    }

    /// Inside an existing project, a subfolder points at that project: Add is off and Show It is offered.
    func testASubfolderOfAnExistingProjectIsThatProject() async throws {
        let seed = try await daemon.seed(projectName: "demo")
        try FileManager.default.createDirectory(at: seed.repo.appending(path: "src"), withIntermediateDirectories: true)
        launchApp()
        openSheet()
        XCTAssertTrue(element("add-project-row-demo").waitForExistence(timeout: 10))
        element("add-project-open-demo").click()
        let src = element("add-project-row-src")
        XCTAssertTrue(src.waitForExistence(timeout: 10), "didn't open demo")
        XCTAssertTrue(element("add-project-existing-note").waitForExistence(timeout: 5), "the project's own folder isn't marked existing")
        XCTAssertFalse(element("add-project-add").isEnabled, "Add is offered inside an existing project")
        src.click()
        XCTAssertTrue(element("add-project-repo-note").waitForExistence(timeout: 5), "no note for a subfolder of the project")
        XCTAssertTrue(element("add-project-existing-note").exists)
        XCTAssertFalse(element("add-project-add").isEnabled, "Add is offered for a subfolder of an existing project")
    }
}
