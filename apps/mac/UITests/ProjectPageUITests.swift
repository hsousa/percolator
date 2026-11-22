import PercolatorProtocol
import XCTest

/// The project page (#892, ADR 0020): selecting a project header shows it (Overview / Settings); New Session and
/// archived Restore work from it; the home is its own row under the header.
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
        // The home and `feature` are live; nothing waits.
        XCTAssertTrue(element("project-live").waitForExistence(timeout: 10))
        XCTAssertEqual(shown("project-live"), "2")
        XCTAssertTrue(shown("project-defaults").hasPrefix("Claude · "), "defaults read \(shown("project-defaults"))")
        XCTAssertTrue(element("project-history-empty").waitForExistence(timeout: 10))

        // The home is a row of its own, under the header.
        let home = homeRow()
        XCTAssertTrue(home.exists, "the home has no row")
        XCTAssertGreaterThan(home.frame.minY, projectHeader().frame.minY, "the home row isn't under the header")
        home.click()
        waitForHomeTitle()
        XCTAssertFalse(element("project-page").exists, "the home row left the project page up")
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

        selectHome()
        waitForHomeTitle()
        projectHeader().click()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10), "the page didn't come back on Settings")

        selectHome()
        projectHeader().rightClick()
        let item = element("project-settings-demo")
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10), "Project Settings… didn't open the page's Settings")
    }
}
