import PercolatorProtocol
import XCTest

/// The project Settings' Worktree Setup section (#1375): each field writes its key to the User layer, and a value
/// changed elsewhere shows in its field.
final class WorktreeSetupSettingsUITests: PercolatorUITestCase {
    /// The project's User-layer value of `key`, as the daemon publishes it.
    private func userValue(_ key: ProjectSettingKey, project: ProjectID) async throws -> ProjectSettingValue? {
        try await daemon.withConnection { _, welcome in
            welcome.snapshot.projects.first { $0.id == project }?.settings?[key].user
        }
    }

    private func waitForUser(_ key: ProjectSettingKey, _ value: ProjectSettingValue, project: ProjectID) async throws {
        _ = try await daemon.poll("\(key.rawValue) written", timeout: .seconds(10)) {
            try await self.userValue(key, project: project) == value ? true : nil
        }
    }

    /// Clicks the field, types `text`, then commits by clicking `next` (the field loses focus).
    private func type(_ text: String, into id: String, thenClick next: String) {
        let field = element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no \(id)")
        field.click()
        field.typeText(text)
        element(next).click()
    }

    func testEachFieldWritesItsKeyAndShowsAChangeMadeElsewhere() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let project = seed.project.id
        launchApp()
        openProjectSettings()
        XCTAssertTrue(element("settings-worktree-setup-command").waitForExistence(timeout: 10), "no Worktree Setup section")

        type("make deps", into: "settings-worktree-setup-command", thenClick: "settings-worktree-setup-copy")
        try await waitForUser(.setupCommand, .string("make deps"), project: project)
        // The person's own command is applied: no withheld note.
        XCTAssertFalse(element("settings-worktree-setup-command-withheld").exists, "the person's own command shows as withheld")

        type(".env, config/*.local", into: "settings-worktree-setup-copy", thenClick: "settings-worktree-setup-link")
        try await waitForUser(.setupCopy, .strings([".env", "config/*.local"]), project: project)

        type("node_modules", into: "settings-worktree-setup-link", thenClick: "settings-worktree-teardown-command")
        try await waitForUser(.setupLink, .strings(["node_modules"]), project: project)

        element("settings-worktree-teardown-command").typeText("make clean")
        element("settings-worktree-setup-copy").click()
        try await waitForUser(.teardownCommand, .string("make clean"), project: project)

        element("settings-worktree-setup-wait").click()
        try await waitForUser(.setupWait, .bool(true), project: project)

        // Changed elsewhere (another client): the field follows.
        try await daemon.withConnection { client, _ in
            let params = UpdateProjectSettingParams(projectID: project, key: .setupLink, user: .set(.strings(["vendor", "Pods"])))
            _ = try await client.request(.projectUpdateSetting(params))
        }
        let shown = NSPredicate(format: "value == %@", "vendor, Pods")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: element("settings-worktree-setup-link"))], timeout: 10),
            .completed, "Link Folders shows \"\(element("settings-worktree-setup-link").value as? String ?? "")\"")
    }

    func testANonGitProjectHasNoSetupSection() async throws {
        let folder = daemon.home.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        }
        launchApp()
        openProjectSettings("plain")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-worktree-setup-command").exists, "a non-git project shows worktree setup")
    }
}
