import PercolatorClient
import PercolatorProtocol
import XCTest

/// Remove Project (#242): from the project header menu and from Project Settings; running work named in the dialog;
/// deleting worktrees keeps a dirty one and says so.
final class RemoveProjectUITests: PercolatorUITestCase {
    private func daemonProjects() async throws -> [Project] {
        try await daemon.withConnection { _, welcome in welcome.snapshot.projects }
    }

    private func openRemoveFromHeaderMenu(_ project: String = "demo") {
        let header = projectHeader(project)
        XCTAssertTrue(header.waitForExistence(timeout: 20), "no header for \(project)")
        header.rightClick()
        let item = element("project-remove-\(project)")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the header menu has no Remove Project…")
        item.click()
    }

    private func waitUntilRemovedInDaemon(_ id: ProjectID) async throws {
        _ = try await daemon.poll("the daemon forgot the project", timeout: .seconds(20)) {
            try await daemonProjects().contains { $0.id == id } ? nil : true
        }
        let left = try await daemon.sessions().filter { $0.projectID == id }
        XCTAssertTrue(left.isEmpty, "the daemon still has sessions of the removed project")
    }

    func testRemovingFromTheHeaderMenuDropsTheProject() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openRemoveFromHeaderMenu()
        let confirm = element("remove-project-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no confirmation")
        XCTAssertTrue(element("remove-project-confirm-worktrees").exists, "an owned worktree on record offers no worktree deletion")
        confirm.click()
        waitUntilGone("project-header-demo", timeout: 20)
        waitUntilGone("session-row-feature")
        try await waitUntilRemovedInDaemon(seed.project.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: seed.repo.path), "the project folder was touched")
    }

    func testRemovingFromProjectSettings() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        let remove = element("settings-remove-project")
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "Settings has no Remove Project…")
        remove.click()
        let confirm = element("remove-project-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no confirmation")
        XCTAssertFalse(element("remove-project-confirm-worktrees").exists, "a project without owned worktrees offers deleting them")
        confirm.click()
        waitUntilGone("project-header-demo", timeout: 20)
        try await waitUntilRemovedInDaemon(seed.project.id)
    }

    func testRunningWorkIsNamedAndCancelKeepsTheProject() async throws {
        try installWorkingFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1]
        let (client, _) = try await daemon.connect()
        try await client.prompt("keep working", to: feature.agents[0].id)
        await client.close()
        _ = try await daemon.poll("the agent is working", timeout: .seconds(20)) {
            try await daemon.sessions().first { $0.id == feature.id }?.agents.first?.turn != nil ? true : nil
        }
        launchApp()
        openRemoveFromHeaderMenu()
        XCTAssertTrue(element("remove-project-confirm").waitForExistence(timeout: 5), "no confirmation")
        let sentence = "1 agent is running and will stop."
        let named = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", sentence, sentence)).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 5), "the dialog doesn't name the working agent")
        element("remove-project-cancel").click()
        waitUntilGone("remove-project-confirm")
        XCTAssertTrue(projectHeader().exists, "cancel removed the project")
        let projects = try await daemonProjects()
        XCTAssertTrue(projects.contains { $0.id == seed.project.id }, "cancel removed the project in the daemon")
    }

    func testDeletingWorktreesKeepsADirtyOneAndSaysSo() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        guard case let .worktree(path, _, _, _) = seed.sessions[1].workspace else { return XCTFail("feature has no worktree") }
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        launchApp()
        openRemoveFromHeaderMenu()
        let deleting = element("remove-project-confirm-worktrees")
        XCTAssertTrue(deleting.waitForExistence(timeout: 5), "no Remove and Delete Worktrees")
        deleting.click()
        let kept = element("remove-project-kept")
        XCTAssertTrue(kept.waitForExistence(timeout: 20), "no kept-worktrees alert")
        let listed = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", path, path)).firstMatch
        XCTAssertTrue(listed.exists, "the alert doesn't list the kept worktree")
        kept.click()
        waitUntilGone("remove-project-kept")
        waitUntilGone("project-header-demo", timeout: 20)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/wip.txt"), "the dirty worktree was deleted")
        try await waitUntilRemovedInDaemon(seed.project.id)
    }
}
