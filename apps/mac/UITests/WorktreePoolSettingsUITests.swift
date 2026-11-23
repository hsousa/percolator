import PercolatorProtocol
import XCTest

/// The project Settings' Worktree Pool section (#750): the live counts, a row writing its key, Empty Pool with its
/// confirmation.
final class WorktreePoolSettingsUITests: PercolatorUITestCase {
    /// Waits until the element's label or value contains `text`.
    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text); it shows \"\(element(id).label)\" / \"\(element(id).value as? String ?? "")\"", file: file, line: line)
    }

    func testTheSectionShowsTheCountsWritesARowAndEmptiesThePool() async throws {
        // On the VM's small disk the archive's low-space check would trash the free slot before the counts show it.
        try daemon.disableLowSpaceReclaim()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "kept", "done"])
        let done = seed.sessions[2]
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: done.id, removeWorktree: false, force: false)))
        }
        launchApp()
        openProjectSettings()
        XCTAssertTrue(element("settings-worktree-counts").waitForExistence(timeout: 10), "no Worktree Pool section")
        expectText("settings-worktree-counts", contains: "1 free · 1 in use")

        // A row writes its key (User layer) and the daemon keeps it.
        element("settings-worktree-reuse").click()
        _ = try await daemon.poll("reuse turned off", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.settings?[.reuseWorktrees].user == .bool(false) ? true : nil
            }
        }

        // Empty Pool asks first, then leaves only the held worktree.
        element("settings-worktree-empty").click()
        let sheet = app.sheets.firstMatch
        let container = sheet.waitForExistence(timeout: 5) ? sheet : app.dialogs.firstMatch
        let confirm = container.buttons["Empty Pool"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no Empty Pool in the confirmation")
        confirm.click()
        expectText("settings-worktree-counts", contains: "0 free · 1 in use")
        _ = try await daemon.poll("the pool emptied", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.worktreePool == WorktreePoolCounts(free: 0, held: 1) ? true : nil
            }
        }
        XCTAssertFalse(element("settings-worktree-empty").isEnabled, "Empty Pool stays enabled with nothing free")
    }

    /// The steppers show their value as visible text and follow a step (#875); `accessibilityValue` alone hid it.
    func testTheSteppersShowTheirValue() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        XCTAssertTrue(element("settings-worktree-max-free-value").waitForExistence(timeout: 5), "Free Worktrees Kept shows no value")
        XCTAssertTrue(element("settings-worktree-idle-days-value").exists, "Prune After Days Unused shows no value")
        let before = element("settings-worktree-max-free-value").value as? String ?? ""
        XCTAssertFalse(before.isEmpty, "the visible value text is empty")
        app.steppers["settings-worktree-max-free"].incrementArrows.firstMatch.click()
        let changed = NSPredicate(format: "value != %@", before)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: changed, object: element("settings-worktree-max-free-value"))], timeout: 10), .completed, "the shown value did not follow the stepper: was \"\(before)\", now \"\(element("settings-worktree-max-free-value").value as? String ?? "")\", stepper value \"\(app.steppers["settings-worktree-max-free"].value as? String ?? "")\"")

    }

    func testANonGitProjectHasNoPoolSection() async throws {
        let folder = daemon.home.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await daemon.withConnection { client, _ in
            _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        }
        launchApp()
        openProjectSettings("plain")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-worktree-counts").exists, "a non-git project shows a worktree pool")
    }
}
