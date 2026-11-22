import PercolatorProtocol
import XCTest

/// The project page (#892, ADR 0020): selecting a project header shows it (Overview / Settings); New Session and
/// archived Restore work from it; the root session is its own row under the header.
final class ProjectPageUITests: PercolatorUITestCase {
    /// What `id` shows: a grouped Form's accessibility copy carries a `Text` as its label or its value.
    private func shown(_ id: String) -> String {
        let element = element(id)
        let label = element.label
        return label.isEmpty ? (element.value as? String ?? "") : label
    }

    func testTheHeaderOpensTheProjectsOverview() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openProjectPage()
        waitForWindowTitle("demo")
        XCTAssertTrue(element("project-location").waitForExistence(timeout: 10))
        let location = shown("project-location")
        XCTAssertTrue(location.contains("repos/demo"), "the location reads \(location), not \(seed.repo.path)")
        // The root session and `feature` are live; nothing waits.
        XCTAssertTrue(element("project-live").waitForExistence(timeout: 10))
        XCTAssertEqual(shown("project-live"), "2")
        XCTAssertTrue(shown("project-defaults").hasPrefix("Claude · "), "defaults read \(shown("project-defaults"))")
        XCTAssertTrue(element("project-history-empty").waitForExistence(timeout: 10))

        // The root session is a row of its own, under the header.
        let root = rootRow()
        XCTAssertTrue(root.exists, "the root session has no row")
        XCTAssertGreaterThan(root.frame.minY, projectHeader().frame.minY, "the root row isn't under the header")
        root.click()
        waitForRootTitle()
        XCTAssertFalse(element("project-page").exists, "the root row left the project page up")
    }

    /// #893: archiving a project's last session leaves the project: its header alone in the sidebar, the session in its
    /// page's history.
    func testArchivingTheLastSessionLeavesTheProjectWithItsHeaderAlone() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try await daemon.archive(seed.root)
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20), "the emptied project left the sidebar")
        XCTAssertFalse(rootRow().exists, "the archived session is still a row")
        openProjectPage()
        XCTAssertTrue(element("project-history-row-\(seed.root.id.description)").waitForExistence(timeout: 10))
        XCTAssertTrue(element("project-new-session").exists, "the emptied project's page offers no New Session")
    }

    func testNewSessionFromThePageOpensItForThatProject() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectPage()
        let button = element("project-new-session")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        openNewSession { button.click() }
        XCTAssertEqual(element("palette-new-session-project").label, "demo", "New Session isn't on the page's project")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-new-session")
        XCTAssertTrue(element("project-page").exists, "closing it left the project page")
    }

    func testRestoreFromThePageReturnsTheSessionAndSelectsIt() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1]
        try await daemon.archive(feature)
        launchApp()
        openProjectPage()
        XCTAssertTrue(element("project-history-row-\(feature.id.description)").waitForExistence(timeout: 10))
        element("project-restore-\(feature.id.description)").click()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 10), "the restored session isn't in the sidebar")
        waitForWindowTitle("feature")
    }

    /// Settings on the page are the project's settings form; the header menu's Project Settings… opens them directly,
    /// and the page comes back on the part it showed last.
    func testSettingsAreOnThePage() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))

        selectRoot()
        waitForRootTitle()
        projectHeader().click()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10), "the page didn't come back on Settings")

        selectRoot()
        projectHeader().rightClick()
        let item = element("project-settings-demo")
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10), "Project Settings… didn't open the page's Settings")
    }
}
