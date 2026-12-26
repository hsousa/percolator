import PercolatorProtocol
import XCTest

/// The sidebar's full tree (#894): a hover chevron after a project's name collapses it (count and worst-state wording on the
/// header, no session rows), the name opens the project page, an empty project is its header alone, and a session row
/// keeps its title one line with its details in the label.
final class SidebarTreeUITests: PercolatorUITestCase {
    func testTheChevronCollapsesAndExpandsAProjectPerClient() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        XCTAssertTrue(rootRow().waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-feature").exists)

        projectHeader().hover()
        let chevron = element("project-collapse-demo")
        XCTAssertTrue(chevron.waitForExistence(timeout: 10), "hovering the header shows no chevron")
        chevron.click()
        waitUntilGone("session-row-feature")
        XCTAssertFalse(rootRow().exists, "a collapsed project still lists its sessions")
        XCTAssertTrue(projectHeader().exists)
        XCTAssertTrue(projectHeader().label.contains("2"), "the collapsed header says nothing of its count: \(projectHeader().label)")

        projectHeader().hover()
        XCTAssertTrue(chevron.waitForExistence(timeout: 10))
        chevron.click()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 10), "expanding brought the sessions back")
    }

    func testTheNameOpensTheProjectPageEvenWhileCollapsed() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(rootRow().waitForExistence(timeout: 20))
        projectHeader().hover()
        element("project-collapse-demo").click()
        waitUntilGone("session-row-demo")
        projectHeader().click()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "the header name no longer opens the page")
    }

    func testAnEmptyProjectIsItsHeaderAlone() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try await daemon.archive(seed.root)
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        XCTAssertFalse(rootRow().exists)
        XCTAssertEqual(projectHeader().label, "demo", "an empty project's header says more than its name: \(projectHeader().label)")
    }

    func testASessionRowCarriesItsDetailsInTheLabelNotAsASubtitle() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertTrue(row.label.contains("Worktree"), "the worktree is in the label: \(row.label)")
        XCTAssertLessThan(row.frame.height, 40, "a session row is one line: \(row.frame)")
    }
}
