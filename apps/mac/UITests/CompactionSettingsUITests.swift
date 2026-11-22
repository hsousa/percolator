import PercolatorProtocol
import XCTest

/// The project Settings' Context section (#911): the Compact After picker and the idle toggle write
/// `agent.autoCompactAfter` / `agent.idleCompaction` to the User layer.
final class CompactionSettingsUITests: PercolatorUITestCase {
    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@", text, text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testTurningThresholdOffAndIdleOffWritesBothKeys() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        let picker = element("settings-compact-after")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no Context section")
        XCTAssertTrue(waitForValue(of: picker, toContain: "400k"), "the picker isn't on the built-in: \(picker.value ?? "")")
        picker.click()
        app.menuItems["Off"].click()
        XCTAssertTrue(waitForValue(of: picker, toContain: "Off"), "the pick didn't stick: \(picker.value ?? "")")
        element("settings-compact-idle").click()
        _ = try await daemon.poll("both keys in the User layer", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                let settings = welcome.snapshot.projects.first { $0.id == seed.project.id }?.settings
                return settings?[.autoCompactAfter].user == .int(0) && settings?[.idleCompaction].user == .bool(false) ? true : nil
            }
        }
    }

    func testANonGitProjectHasNoCompactionRows() async throws {
        let folder = daemon.home.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        }
        launchApp()
        openProjectSettings("plain")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-compact-after").exists)
    }
}
