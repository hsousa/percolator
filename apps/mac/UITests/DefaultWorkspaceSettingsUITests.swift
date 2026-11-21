import PercolatorProtocol
import XCTest

/// The project Settings' New Sessions section (#874): the Workspace picker writes `sessions.defaultWorkspace` and New
/// Session's Project default follows it.
final class DefaultWorkspaceSettingsUITests: PercolatorUITestCase {
    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@", text, text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testPickingProjectFolderWritesTheKeyAndNewSessionFollows() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        let picker = element("settings-new-session-workspace")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no New Sessions section")
        XCTAssertTrue(waitForValue(of: picker, toContain: "Worktree"), "the picker isn't on the built-in: \(picker.value ?? "")")
        picker.click()
        app.menuItems["Project Folder"].click()
        XCTAssertTrue(waitForValue(of: picker, toContain: "Project Folder"), "the pick didn't stick: \(picker.value ?? "")")
        _ = try await daemon.poll("defaultWorkspace root in the User layer", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.settings?[.defaultWorkspace].user == .string("root") ? true : nil
            }
        }

        newSessionButton().click()
        let prompt = element("new-session-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        prompt.click()
        prompt.typeText("Fix login")
        let hint = element("new-session-workspace-hint")
        XCTAssertTrue(hint.waitForExistence(timeout: 10), "no Project default caption")
        let text = "Uses the project folder · Set in Project Settings"
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR value == %@", text, text), object: hint)
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 10), .completed, "caption: \(hint.label) \(hint.value ?? "")")
    }

    func testANonGitProjectHasNoWorkspacePicker() async throws {
        let folder = daemon.home.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        }
        launchApp()
        openProjectSettings("plain")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-new-session-workspace").exists, "a non-git project shows the workspace picker")
    }
}
